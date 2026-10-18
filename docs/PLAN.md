# English Assistant — implementation plan

A personal iOS app. The phone sits near me while I record myself on a separate camera. It
listens and gives live feedback on my English: mistakes, better wording, and words I said
unclearly. Voice triggers switch it into a "help me say this" mode, in Russian or English.

## 1. Core decisions

| Topic | Decision |
|---|---|
| Platform | iOS 26+, Swift 6, SwiftUI, Observation, SwiftData. iOS 26 is needed for `SpeechAnalyzer`. |
| Role of the phone | **Listen only.** No video capture. The screen stays awake during a session (`isIdleTimerDisabled`), so no background-audio mode is needed. |
| Audience | Just me. Install from Xcode or TestFlight. No accounts, no App Store review. |
| Backend | **None.** The app calls Vercel AI Gateway directly. |
| API key | I enter my Vercel AI Gateway key in Settings. It is stored in the **Keychain**. If a Gateway call is needed and no key is saved, the app asks for it. |
| Explanations | Always in English. |
| Transcription | Pluggable: on-device Apple, or a Gateway speech-to-text model. Picked in Settings. |
| Analysis | Pluggable: any Gateway language model. Picked in Settings. |

Default models (all changeable in Settings):

- Transcription: **On-device (Apple)**. It's free and needs no key. Cloud alternative: `google/gemini-3.5-transcribe-live`.
- Per-sentence analysis: `anthropic/claude-haiku-5.5`, thinking off. Fallback: `openai/gpt-6-luna`.
- Help mode / "explain more": `anthropic/claude-sonnet-5.5`, thinking off.
- Pronunciation: confidence-based, which is free. Optional: Azure Pronunciation Assessment, with its own key in Settings.

## 2. Architecture

```
┌───────────────────────────────── iOS app ─────────────────────────────────┐
│ AudioEngine (AVAudioEngine mic tap, voice-processing on)                  │
│   └─► resample 16 kHz mono ─► AudioRingBuffer (last 30 s)                 │
│                    │                                                      │
│                    ▼                                                      │
│ Transcriber (protocol)                                                    │
│   ├ AppleTranscriber        SpeechAnalyzer, en-US / ru-RU, on-device       │
│   ├ GatewayStreamTranscriber WebSocket streaming (Phase 0 spike)          │
│   └ GatewayClipTranscriber   VAD-cut clips → REST transcription endpoint  │
│                    │  TranscriptEvent(partial|final, words, confidence,   │
│                    ▼                   timestamps, locale)                │
│ SessionCoordinator                                                        │
│   ├ TriggerDetector   ("help in russian" / "help in english")             │
│   ├ ModeStateMachine  (english ↔ helpRussian ↔ helpEnglish)               │
│   ├ SentenceSegmenter (final + pause ⇒ sentence)                          │
│   ├ ClarityScorer     (word confidence + LLM "misheard" flags)            │
│   └ GatewayClient ─────────────────────────────┐                          │
│ FeedbackStore (SwiftData) ─► UI                │                          │
│ KeychainStore (Gateway key, optional Azure key)│                          │
└────────────────────────────────────────────────┼──────────────────────────┘
                                                 ▼ HTTPS, Bearer <key>
                                     Vercel AI Gateway
              /v1/models (public)  ·  /v1/chat/completions  ·  transcription
```

### Gateway calls from Swift

- **Model list:** `GET https://ai-gateway.vercel.sh/v1/models`. It needs no key. Cache it for 24 h and filter by `type` and `tags`.
- **Analysis and help:** the OpenAI-compatible `POST /v1/chat/completions` with `stream: true`, and `response_format` set to a JSON schema. Phase 0 checks which providers honor the schema. If one doesn't, ask for JSON in the prompt and parse it leniently.
- **Clip transcription:** `POST /v4/ai/transcription-model` with base64 audio. This is documented in the Gateway's speech-to-text docs.
- **Streaming transcription:** a WebSocket. Its protocol is only documented through the JS AI SDK, so Phase 0 reverse-engineers it from `@ai-sdk/gateway`.

### Module layout

```
EnglishAssistant/
  App/              entry point, dependency container
  Audio/            AudioEngine, AudioRingBuffer, VoiceActivityDetector
  Transcription/    Transcriber protocol + Apple / GatewayStream / GatewayClip
  Session/          SessionCoordinator, ModeStateMachine, TriggerDetector, SentenceSegmenter
  Gateway/          GatewayClient (chat, SSE parsing, transcription), ModelCatalog
  Analysis/         prompts, Codable result schemas, AnalysisService, HelpService
  Pronunciation/    ClarityScorer, AzurePronunciationClient (optional)
  Settings/         SettingsStore (UserDefaults), KeychainStore, APIKeySheet
  Persistence/      SwiftData: Session, Utterance, FeedbackItem, DictionaryTerm
  UI/               LiveView, FeedbackLine, HelpCard, SessionReviewView, SettingsView
EnglishAssistantTests/  fixtures/ (my recorded clips), unit + pipeline tests
tools/evals/        prompt eval set + script comparing models (quality, latency)
```

## 3. Features in detail

### 3.1 API key handling

- In Settings, the Gateway key field shows as `••••1234`. There are Replace, Remove and **Test key** buttons. Test sends a 1-token request to the selected analysis model.
- **When no key is saved**, the app shows `APIKeySheet` with a paste field and a link to the Vercel dashboard. This happens at the start of a session, or whenever a Gateway call is about to run. Saving the key retries the action that needed it.
- **A 401 from the Gateway** marks the key invalid and shows the same sheet.
- The key is never logged and never stored in SwiftData. Keychain access is `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
- An optional Azure Speech key and region are handled the same way, in the Pronunciation section.

### 3.2 Live analysis (English mode)

1. A final transcript segment plus a pause of at least ~0.7 s (configurable) counts as one sentence.
2. Send the sentence, the last 3 sentences, the dictionary and my preferences to the analysis model.
3. The model returns this schema. Short output means fast replies.

```jsonc
{
  "ok": false,                       // true ⇒ nothing else returned
  "items": [{
    "kind": "grammar | word_choice | wording | filler | likely_misheard",
    "original": "I am agree",
    "suggestion": "I agree",
    "why": "‘agree’ is a verb; no ‘am’ needed",   // ≤ 12 words
    "severity": "low | medium | high"
  }],
  "better_version": "…"              // only if the sentence can be said much better
}
```

Prompt rules:
- Judge it as **spoken** English for a video. Don't nitpick casual speech that is correct.
- Never flag dictionary terms. A word that sounds like a dictionary term is that term.
- **Tell transcription errors apart from my errors.** If a word is probably a misrecognition, return `likely_misheard` with what I probably said. This feeds the clarity feature instead of counting as a grammar mistake.
- Strictness level and US/UK English come from Settings.
- Keep the system prompt fixed and put it first, so prompt caching works.

### 3.3 Pronunciation and clarity

There are three tiers. Each tier needs the one before it.

1. **Free, built in.** Combine:
   - the transcriber's per-word confidence (low confidence means unclear), and
   - the LLM's `likely_misheard` items (the transcript showed X, I probably said Y).

   This gives a clarity score per sentence, highlighted words, and a "words you often blur" list for each session and over time.
2. **Optional: Azure AI Speech Pronunciation Assessment.** It scores accuracy, fluency, prosody and individual sounds.
   - Run it in the background on each sentence's audio, taken from the `AudioRingBuffer`.
   - It needs a separate Azure key and is not available through the Gateway.
   - Verify early that unscripted mode (no reference text) works the way we need.
3. **Experimental: an audio-capable LLM through the Gateway.** Send a sentence clip with "give pronunciation feedback". The feedback is descriptive rather than a score, less reliable than Azure, and costs more. Keep it behind a setting.

### 3.4 Voice triggers: help mode

```
              "help in russian"                         silence ≥ N s
  ENGLISH ───────────────────────► HELP_RU (ru-RU STT) ───────────────► show phrasings ─► ENGLISH
     │        "help in english"                         or end phrase
     └───────────────────────────► HELP_EN (en-US STT) ───────────────► show phrasings ─► ENGLISH
```

- **Detection.** Check partial results too, so it reacts fast. Normalize the text, then fuzzy-match against the trigger phrases set in Settings, allowing for mishearings like "help and russian". The trigger phrase itself is removed and never analyzed.
- **Switching language with no lost words.**
  - On-device: preload the ru-RU `SpeechTranscriber` model when the session starts.
  - Cloud: reconnect with a Russian language hint.
  - Either way, replay audio from the `AudioRingBuffer` starting at the trigger's end timestamp. That covers what I say during the ~300 ms switch.
- **End of request.** Silence for N seconds (default 2 s), or an end phrase (default "готово" or "done"). There is also a large on-screen Done button.
- **Response.** The help model returns 2–3 English phrasings, each with a tone tag (neutral, casual, formal), shown as a large teleprompter-style card. While the card is on screen, normal per-sentence feedback is paused. Tap or say the next sentence to dismiss it.
- **Session log.** Help segments are timestamped from the session start, so I can find and cut them in my video editor. The review screen shows a list of them.

### 3.5 Settings

- **Gateway key** (§3.1).
- **Transcription engine:** "On-device (Apple)" plus Gateway transcription models. Streaming models (`websocket-transcription` tag) are listed first; clip-based models like `microsoft/mai-transcribe-2`, which supports `phraseList`, come after.
- **Analysis model**, **Help model**, **Fallback model:** Gateway language models, with input and output price per million tokens shown.
- **Pronunciation:** Off / Confidence-based / Azure (key + region) / Audio LLM (with its own model picker).
- **Custom dictionary:** terms, each with an optional "sounds like" hint. It is sent to:
  - the transcriber's custom vocabulary (Apple's contextual strings, Gemini `customVocabulary`, MAI `phraseList`), and
  - the analysis prompt.
- **Trigger phrases**, end phrase, silence timeout.
- **Feedback:** which kinds to show, strictness, US/UK English.
- **Cost meter:** cost per session, worked out from token usage and catalog prices.

### 3.6 UI (use the `frontend-design` skill's process)

The skill is written for the web. Use its method for SwiftUI anyway: a token system (color, type, layout), checking the plan against the brief, restraint, one memorable element. Brief: **readable at a glance from 1–2 m while I talk to a different camera**. The phone sits next to that camera.

- **Live screen:**
  - The latest feedback item in very large type, with the suggestion more prominent than the original.
  - A mode indicator (EN, Help RU, Help EN).
  - A clarity meter.
  - The live partial transcript in small type, for confidence that it hears me.
- **Help card:** takes over the screen, phrasings in teleprompter size.
- **Session review:** the full transcript. Highlights show mistakes and unclear words; tap one for "explain more" from the help model. Also the list of help segments with timestamps, and the session cost.
- **Settings:** a standard grouped Form.

## 4. Implementation phases

**Phase 0: risk spikes (about 2 days)**
1. `SpeechAnalyzer`: check live latency, per-word confidence, custom vocabulary support, and the cost of switching from en-US to ru-RU.
2. Gateway chat completions from Swift: streaming SSE, `response_format` JSON schema with Haiku 5.5 and GPT-6 Luna, and how fast the first tokens arrive.
3. Gateway streaming STT protocol (read `@ai-sdk/gateway`). If it's impractical, keep only `GatewayClipTranscriber`.

**Phase 1: walking skeleton**
- KeychainStore + APIKeySheet.
- ModelCatalog + Settings pickers.
- AudioEngine + AppleTranscriber.
- AnalysisService.
- A basic live screen.
- *Done when:* I say a sentence with a mistake and see the correction in under ~1.5 s.

**Phase 2: help mode**
- TriggerDetector, ModeStateMachine, ring-buffer replay, HelpService, HelpCard.
- *Done when:* "help in russian … [Russian request] … [pause]" shows English phrasings and the app returns to English mode.

**Phase 3: sessions and review**
- SwiftData persistence, SessionReviewView, "explain more", help segment timestamps, cost meter.

**Phase 4: clarity**
- ClarityScorer (tier 1), highlighted words, history of words I blur.
- Then the optional Azure tier.

**Phase 5: cloud transcribers**
- GatewayClipTranscriber with VAD, plus GatewayStreamTranscriber if the spike worked.
- Per-model option mapping (vocabulary, language hints), reconnecting before Gemini's 10-minute session limit.

**Phase 6: polish**
- Design pass with the skill, error and offline states, battery and thermal checks over 30-minute sessions.

## 5. Testing

- **Audio fixtures:** record about 20 clips of myself (typical mistakes, dictionary terms, both triggers, Russian requests). Replay them through the full pipeline in tests; `SpeechAnalyzer` accepts files.
- **Prompt evals:** `tools/evals/`, a JSON set of sentences with the issues I expect. A script runs it against several Gateway models and reports quality and latency. This is how to choose the defaults.
- **Unit tests:** TriggerDetector fuzzy matching, ModeStateMachine transitions, SentenceSegmenter, Gateway SSE parsing.

## 7. Phase 0 findings (2026-10-18)

- **SpeechAnalyzer (iOS 26 SDK):** custom vocabulary goes in `AnalysisContext.contextualStrings[.general]`. Per-run `transcriptionConfidence` and `audioTimeRange` attributes are available. A language switch means building a new `SpeechAnalyzer`; both locales are reserved and downloaded when a session starts. Speed and accuracy on a real device are **not measured yet**.
- **Gateway streaming STT works directly from Swift.** No token minting is needed:
  - URL: `wss://ai-gateway.vercel.sh/v4/ai/transcription-model?ai-model-id=<id>`
  - Auth: WebSocket subprotocols `ai-gateway-transcription.v1` and `ai-gateway-auth.<API key>`
  - Messages: a `transcription-stream.start` JSON frame (`inputAudioFormat`, `providerOptions`), then binary PCM frames, then `transcription-stream.audio-done`
  - Replies: `transcript-partial`, `transcript-final`, `transcript-delta`, `finish` and `error` parts
- **Chat:** `POST /v1/chat/completions` supports `response_format: json_schema`, fallbacks via `providerOptions.gateway.models`, and `reasoning: {enabled: false}`.
- **Key check:** `GET /v1/credits`.
- **Not verified yet** (there was no key on the dev machine): real Gateway calls, and whether each provider follows the JSON schema. Replies are decoded leniently either way.

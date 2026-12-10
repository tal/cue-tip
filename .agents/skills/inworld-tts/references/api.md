# Inworld TTS API reference notes

## Non-streaming and HTTP streaming

Send JSON with `Content-Type: application/json`. Both HTTP endpoints document this camelCase request body.

```json
{
  "text": "Your text here",
  "voiceId": "Sarah",
  "modelId": "inworld-tts-2",
  "audioConfig": {
    "audioEncoding": "MP3",
    "speakingRate": 1
  },
  "deliveryMode": "BALANCED",
  "language": "AUTO"
}
```

- **Non-streaming** returns one JSON object. Base64-decode its top-level `audioContent` to obtain the MP3 bytes. For batch generation, save each decoded response separately.
- **HTTP streaming** returns newline-delimited JSON (NDJSON). Buffer partial lines across network reads and parse each complete line, including any final line without a newline. Decode each `result.audioContent` separately and feed the bytes in order to a player that supports incremental MP3. Treat metadata-only messages as non-audio and handle HTTP failures and stream errors. Preserve streaming through any backend proxy, and propagate player cancellation upstream.
- **Word timestamps** are opt-in. Add top-level `"timestampType": "WORD"` and read `timestampInfo.wordAlignment` from the non-streaming response or under `result` in streaming messages. Check the endpoint's timing semantics before using streaming timestamps for highlighting.

[Non-streaming API](https://docs.inworld.ai/api-reference/ttsAPI/texttospeech/synthesize-speech.md) · [HTTP streaming API](https://docs.inworld.ai/api-reference/ttsAPI/texttospeech/synthesize-speech-stream.md)

## WebSocket streaming

Use the documented context creation, text, flush, and close messages or the framework's Inworld adapter. Read the WebSocket reference before implementing context lifecycle, authentication, or response handling. The WebSocket request envelope differs from the HTTP JSON body. [WebSocket API](https://docs.inworld.ai/api-reference/ttsAPI/texttospeech/synthesize-speech-websocket.md)

## Optional synthesis features

- **Speaking rate** is available across models through `audioConfig.speakingRate` in the raw HTTP API. Follow the SDK's field naming when using an SDK.
- **Delivery and temperature** use different controls by model. With `inworld-tts-2`, set `deliveryMode` to `STABLE`, `BALANCED`, or `CREATIVE`. Use top-level `temperature` only with supported legacy `inworld-tts-1` and `inworld-tts-1.5*` models.
- **Language** is a BCP-47 tag such as `en-US` or `zh-CN`, or `AUTO` for detection on `inworld-tts-2`. Omit the field on legacy models. On `inworld-tts-2`, inline segments can use `<lang lang="es-ES">perro</lang>`. Tags do not nest. A closing tag restores the request's language or detection.
- **Steering** includes pauses such as `<break time="500ms" />`, emotion and delivery directions such as `[happy]` and `[whispering]`, and nonverbal sounds such as `[sigh]`, `[laugh]`, and `[cough]`. Capitalize words or syllables for emphasis on TTS-2. [Steering](https://docs.inworld.ai/tts/capabilities/steering.md) · [Pause controls](https://docs.inworld.ai/tts/capabilities/pause-controls.md)
- **Voice selection and cloning** use a voice ID from the [List Voices API](https://docs.inworld.ai/api-reference/voiceAPI/voiceservice/list-voices.md) or the ID returned after uploading an authorized reference recording via [Instant Voice Cloning](https://docs.inworld.ai/tts/instant-voice-cloning.md).

## Further documentation

- [TTS quickstart](https://docs.inworld.ai/quickstart-tts.md)
- [TTS overview](https://docs.inworld.ai/tts/tts.md)
- [Inworld API examples](https://github.com/inworld-ai/inworld-api-examples/)
- [Documentation index](https://docs.inworld.ai/llms.txt) and [full documentation for coding agents](https://docs.inworld.ai/llms-full.txt)

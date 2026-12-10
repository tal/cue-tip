---
name: inworld-tts
description: Integrate or troubleshoot the Inworld text-to-speech API in an app, including interactive streaming playback, batch MP3 synthesis, WebSocket pipelines, client authentication, voice selection or cloning, and word timestamps.
---

# Inworld Text-to-Speech

Inspect the app's existing speech path, client and backend boundaries, and playback stack before editing. Identify the intended use case and choose a transport before writing code. Use the request and existing architecture to resolve the choice. Ask one focused question if the use case is still unclear and the answer would change the implementation.

| Use case | Transport and endpoint |
| --- | --- |
| Interactive playback, assistants, chatbots, and previews | Default to HTTP streaming at `POST https://api.inworld.ai/tts/v1/voice:stream`. Start playback as audio arrives. |
| Batch or offline file generation | Use `POST https://api.inworld.ai/tts/v1/voice`. Decode the complete response and write one MP3 per input. |
| Persistent bidirectional speech pipelines or integrations such as LiveKit, Pipecat, and Vapi | Use `wss://api.inworld.ai/tts/v1/voice:streamBidirectional` when the integration calls for a persistent connection. Follow the framework's provider contract when it manages the connection. |

Default to model `inworld-tts-2`, voice ID `Sarah`, MP3 audio, speaking rate `1`, delivery preset `BALANCED`, and language `AUTO`. Use explicit settings from the task when supplied. Read [the API reference notes](references/api.md) for payloads, stream handling, and optional capabilities.

## Authentication

- Read `INWORLD_API_KEY` from the backend environment. Send the complete credential as `Authorization: Basic <api-key>` without additional encoding. Keep it out of source, client bundles, logs, error reports, and chat. Never ask the user to paste it into chat.
- For a browser or distributed client that calls Inworld directly, have the app's authenticated backend obtain a short-lived Inworld token. Prefer an Inworld-minted one-time token for new direct TTS integrations. Send it as `Authorization: Bearer <accessToken>` for HTTP, or use the `bearer_<accessToken>` WebSocket subprotocol in browsers. Mint a fresh one-time token for each request or connection attempt. When the existing backend proxies synthesis, the client can use the app's own authentication with that backend. [Inworld authentication](https://docs.inworld.ai/api-reference/introduction.md) · [One-time tokens](https://docs.inworld.ai/portal/ephemeral-tokens.md)

## Implement and verify

1. Implement through the app's normal speech entry point and validate locally with synthetic audio responses or the existing test infrastructure. For streaming, verify that playback can start before the response finishes and that stopping playback cancels the request.
2. Before authenticated testing, check whether the target backend has `INWORLD_API_KEY` without displaying its value. If missing, finish local validation and ask the user to configure it in their backend environment or secret manager. They can create a key in the [Inworld Portal](https://platform.inworld.ai) if needed.
3. If configured, use a short, nonsensitive text sample to verify the selected mode produces playable audio. Report local and authenticated results separately.

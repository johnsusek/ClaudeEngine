# Reading Transcripts

Decode the conversations the CLI saves to disk.

## Overview

The CLI writes each session to `~/.claude/projects/<project>/<session id>.jsonl`, one frame per line. ``Message`` decodes these lines with `JSONDecoder`, using with the same models it uses for live frames, so a saved conversation and a running one look the same to your code.

@Snippet(path: "ReadTranscript")

A frame type this library does not know becomes ``Message/Kind/unknown(type:)``, and its ``Message/fields`` keep every field, so a newer CLI never breaks decoding. `system` frames keep their fields the same way. Other kinds keep only their typed fields, so a long transcript holds no second copy of itself.

### Lone surrogates

Node sometimes cuts a string through an emoji and writes half of a UTF-16 surrogate pair, which Foundation's JSON parsers reject. When decoding throws, retry with the text ``JSONValue/repairingLoneSurrogates(_:)`` returns.

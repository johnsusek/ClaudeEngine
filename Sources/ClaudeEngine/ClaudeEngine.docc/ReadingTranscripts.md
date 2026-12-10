# Reading Transcripts

Decode the conversations the CLI saves to disk.

## Overview

The CLI writes each session to `~/.claude/projects/<project>/<session id>.jsonl`, one frame per line. ``Message/decode(_:from:)`` reads these lines with the same models it uses for live frames, so a saved conversation and a running one look the same to your code.

@Snippet(path: "ReadTranscript")

A frame type this library does not know becomes ``Message/Kind/unknown(type:)``, and ``Message/raw`` keeps every field, so a newer CLI never breaks decoding.

### Lone surrogates

Node sometimes cuts a string through an emoji and writes half of a UTF-16 surrogate pair, which Foundation's JSON parsers reject. When ``JSONValue/init(parsing:)`` throws, retry with the text ``JSONValue/repairingLoneSurrogates(_:)`` returns.

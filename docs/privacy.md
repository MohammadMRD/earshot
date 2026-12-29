# Privacy

- **Audio and text stay on your device.** Recognition runs there. Earshot has no server, no account, no analytics and no crash reporting.
- **The only downloads** are the app itself and the language packs you choose, which come from [huggingface.co](https://huggingface.co/TelegramMessenger/TinyASR). Like any web server, the hosts of these files see your IP address. Every pack is checked against a SHA-256 hash stored in the app.

## Web

Transcripts are kept in this browser's storage. Recordings are kept in memory until you save them or leave the page. A content security policy lets the page connect only to its own site and Hugging Face. Clearing the site's data removes everything.

## Mac

Everything lies in `~/Library/Application Support/Earshot`: language packs, transcripts, and the audio of recordings, which is kept until you delete the transcript. Deleted items go to the Trash.

| Permission | What for |
| --- | --- |
| Microphone | Your side of a recording, and dictation |
| System Audio Recording | The sound of the app you choose. If you choose all sound, everything the Mac plays except Earshot |
| Accessibility | To press ⌘V when a dictation is finished. Without it, the text is copied for you to paste |

Dictated text is not kept in the history, and its audio is deleted once the text is placed. The text passes through the clipboard for about a second; then your earlier clipboard comes back. Nothing is inserted while a password field is active.

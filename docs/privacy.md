# Privacy

- **Audio and text stay on your device.** Recognition runs there. Earshot has no server, account, analytics or crash reporting.
- **The only downloads** are the app itself and the language packs you choose, which come from [huggingface.co](https://huggingface.co/TelegramMessenger/TinyASR). Like any web server, the hosts of these files see your IP address. Every pack is checked against a SHA-256 hash stored in the app.
- **Updates.** Once a day, the Mac and Android apps ask GitHub for the list of Earshot versions. The request holds nothing about you or your recordings, but like any web server, GitHub sees your IP address. You can turn this off in Settings. Nothing is downloaded or installed until you choose it.

## Mac

Everything lies in `~/Library/Application Support/Earshot`: language packs, transcripts, and the audio of recordings, which is kept until you delete the transcript. Deleted items go to the Trash.

| Permission | What for |
| --- | --- |
| Microphone | Your side of a recording, and dictation. A call recorded with your microphone off does not use it |
| System Audio Recording | The sound of the app you choose. If you choose all sound, everything the Mac plays except Earshot |
| Accessibility | To check text at the cursor and update your words as you speak, or press ⌘V when you finish. Without it, the text is copied for you to paste |

Dictated text is not kept in the history, and its audio is deleted once the text is placed. Live dictation leaves the clipboard alone. If live editing is unavailable, Earshot lends the clipboard to a paste for about a second and then restores it. Nothing is inserted while a password field is active.

Dictation replaces selected text. Earshot holds that text until you finish, so Cancel can put it back; if it cannot see it back in place, it copies it. Your words are copied for you to paste if the field disappears, another app came to the front, or text is selected where they would go.

### Offer to record calls

Off until you turn it on. Then Earshot asks macOS which call apps and browsers have the microphone and sound running, to notice a call and offer to record it. It does not learn who is in the call, opens no microphone and hears nothing before you press Record. The list of apps you never want to be asked about is stored in the settings of Earshot on this Mac.

### AI apps

Off until you turn it on in Settings, under AI apps. Then AI apps that you connect can list, search and read your transcripts through Earshot, also the one being recorded. Earshot opens no network port and sends nothing itself, but **an AI app may send the text it reads to its company**. It gets no audio and no file paths and can change nothing. Switching it off takes effect at once, also for an app that is connected.

A transcript you mark as private is left out as if it did not exist. This binds Earshot only: an AI app that may read all files of your account could open the transcript files itself.

## Android

Language packs, transcripts and recordings lie in the app's private storage. Deleting a transcript deletes its audio, and uninstalling the app removes everything.

| Permission | What for |
| --- | --- |
| Microphone | Recording and dictation |
| Notifications | To show that a recording is running, with buttons to pause and stop it |
| Voice keyboard, if you enable it | To write your words into the field you are in. It reads the text around the cursor to place and correct them |
| Accessibility, if you enable the floating button | To find the active text field and write into it. It reads that field, and on Android 8 to 12 sets its whole text again |

Dictated text is not kept in the history, and its audio is deleted after use. Password fields are skipped. If the field changes, does not tell what is selected, or the screen locks, your words are copied to the clipboard instead. If Cancel cannot put replaced text back, that text is copied.

## Web

Transcripts are kept in this browser's storage. Recordings are kept in memory until you save them or leave the page. A content security policy lets the page connect only to its own site and Hugging Face. Clearing the site's data removes everything.

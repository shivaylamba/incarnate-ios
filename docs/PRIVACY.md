# Privacy

The app runs the integrated inference paths locally and has no cloud inference fallback, analytics or account. Setup scripts explicitly fetch public, pinned model assets, not conversation content. The Apple Speech setup control requests a system-managed locale asset download, separately from processing an audio file. Airplane mode and network traffic capture have not been verified, so this is not a network-audit claim.

Transcripts, decoded audio and results are processed in memory. Starting the microphone requests iOS recording permission and processes buffered input in memory; it does not save a recording. Stop capture in the Audio tab; going to the background cancels it. App-owned installed model storage is excluded from backup. Settings can clear the in-memory transcript/audio result or delete the installed model copies; imported originals and user exports remain under the user's control. For sensitive content choose local storage rather than a synced Files destination and delete exports separately. Obtain permission from all participants before using recordings.

Wearer enrollment requires explicit consent and stores only an averaged voice template in protected application storage excluded from backup. The Audio tab can delete the template. Candidate embeddings stay in memory for comparison and are not exported; audio reports can include experimental identity decisions and should be handled as sensitive data. Enrollment is not authentication.

The optional filler profile stores confirmed-speaker phrase counts, short context excerpts, and review decisions in protected application storage excluded from backup. Each session requires explicit speaker selection and confirmation. Resetting the profile removes its stored history.

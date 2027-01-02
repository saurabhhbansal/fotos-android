# Data safety

The answers for the form in Play Console, App content. The [privacy policy](https://fotos.saurabhbansal.dev/android/privacy/) says the same; change both together.

**What counts** ([Google's page](https://support.google.com/googleplay/android-developer/answer/10787469)): data is *collected* when the app sends it off the phone, no matter to whom. What stays on the phone doesn't count. A transfer the person starts
or clearly expects isn't *sharing*. The developer of Fotos receives only a problem report the person sends; Drime keeps the person's own files. The form asks only whether data leaves the phone, so photos are marked as collected.

| Question | Answer |
|---|---|
| Does the app collect or share data? | Yes |
| Encrypted in transit? | Yes, everything goes over HTTPS |
| How do people make accounts? | "OAuth" (they sign in with their account at Drime) |
| Link to delete the account | `https://fotos.saurabhbansal.dev/android/delete-account/` |
| Can people ask to delete data without deleting the account? | Yes, the same page |
| Independent security review | No |

| Type in the form | What it is | Where it goes | Needed or optional |
|---|---|---|---|
| Photos and videos: photos, videos | originals, edited versions, small copies for assistants | the person's Drime; their own server for assistants | optional: the backup is asked about |
| Location: precise location | the place inside of photos | the person's Drime | optional, part of the original files |
| Location: approximate location | the part of the map on the screen, also after "My location" | OpenFreeMap | optional |
| Personal info: name, email address | the account at Drime; addresses of people invited to an album | Drime | needed to sign in; inviting is optional |
| Personal info: user IDs | the number of the account at Drime | Drime | needed |
| Personal info: other info | names and birthdays given to people, numbers that describe faces | the person's Drime | optional: "Keep people in Drime", off at first |
| App activity: other user-generated content | captions, album names, likes, comments, labels and text found in pictures | the person's Drime; an assistant they connect | needed |
| Device or other IDs | a random number for this phone, made by the app | the person's Drime | needed |
| App info and performance: crash logs, diagnostics | how the app and the phone are set up, how earlier runs ended, and the app's log, in a problem report | the developer, as a mail passed on by the website | optional: only when the person taps Send |
| Personal info: email address (also), App activity: other user-generated content (also) | the address the person types to get an answer, and what they write | the developer, with the report | optional |

For every line: **collected** yes, **shared** no, processed only for a moment no, purpose **app functionality** (user IDs also **account management**; crash logs and diagnostics also **analytics**, which is Google's word for finding faults).

**Tips:** Google Play takes the payment and knows who paid. The app sends nothing about it anywhere and keeps nothing. If the form asks for "Purchase history" because of Google's billing library, answer: collected yes, shared no, optional,
app functionality.

**Not collected**, because it stays on the phone: searches, recognising faces and things, fingerprints, the log unless the person sends it, app usage. There is no advertising, no usage analytics and no crash reporting by itself: a report goes only when the person taps Send. Google's billing library may tell Google how the payment sheet worked. The models' runtime
(ONNX Runtime) could report its use to Microsoft; that is switched off in the manifest and in the code.

What somebody writes in a mail to the developer goes through their mail app and isn't part of the form.

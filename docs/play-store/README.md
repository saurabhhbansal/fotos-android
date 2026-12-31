# Google Play

What is prepared, and what only the owner can do. Nothing here publishes anything by itself. Google's rules were read on 29 and 31 December 2026; read them again before submitting.

| Page | What for |
|---|---|
| [upload.md](upload.md) | The file for Google Play, the key, version numbers, verifying the developer |
| [permissions.md](permissions.md) | Every permission in one line, the declarations for photos and for foreground services |
| [data-safety.md](data-safety.md) | The answers for the Data safety form, the same as in the privacy policy |
| [listing.md](listing.md) | The entry in the store, pictures, age rating and the other questions about content |
| [review.md](review.md) | Notes for the reviewer, demo accounts |
| [closed-test.md](closed-test.md) | 12 testers for 14 days, and what Google asks afterwards |
| [memory.md](memory.md) | What was measured, next to Google's limits |
| [new-phone.md](new-phone.md) | Staying signed in on a new phone, asked for from April 2027 |
| [tips.md](tips.md) | Tips through Google's billing: the products to set up, how to try them, how to leave them out |

## Two builds from one code

| | APK from GitHub | Google Play (`scripts/play-build.sh`) |
|---|---|---|
| Switch | none | `FOTOS_STORE=play`, for Gradle and for Dart (`isFromPlay`) |
| File | `.apk` | `.aab` |
| Look for a new version | yes, at GitHub | not in the file |
| Website, which also has donations | linked | not linked, only the plain pages under `/android/` |
| Report a problem | GitHub | the support page |
| Tips | on the website | through Google's billing, in the app |

`scripts/play_check.py` looks into the finished file: permissions, foreground services, addresses that must not be in it, 64 bit, pages of 16 KB, size.
"Android build" on GitHub with "Build the file for Google Play instead" does both. It sends nothing to Google.

## Only the owner can do this

Free and early, because it takes time:

- [ ] Get Drime's permission in writing (review.md)
- [ ] Ask 15 to 20 people with Android phones whether they would test for two weeks (closed-test.md)

When it is time to publish:

- [ ] Open a Play Console account (25 US dollars once, identity check). A personal account made now needs the closed test. The name and country are public; with sales, so is the full address
- [ ] Create the app and hand over the key that every Fotos so far is signed with (upload.md, step 2). **This can't be changed later**
- [ ] Put the pages under `/android/` online (pull request 4 in fotos-website, on top of 2 and 3)
- [ ] For tips: payments profile and four products (tips.md). It makes the full address public
- [ ] Make the two demo accounts at Drime (review.md)
- [ ] Fill in the forms from these pages, upload the pictures
- [ ] Internal test on the own phones, then the closed test, then ask for production

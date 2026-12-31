# The entry in Google Play

A draft. Every sentence was checked against what the app does on 31 December 2026; check it again with the version that is submitted. Google's rules for these texts: [metadata](https://support.google.com/googleplay/android-developer/answer/9898842). No prices, no "best",
no names of other companies' products beyond Drime, which people need.

| Field | Text |
|---|---|
| App name (30) | Fotos: Gallery & Cloud Backup *(29 characters, a draft: the owner decides, together with the name in the App Store)* |
| Short description (80) | Your photo gallery with backup to your own Drime cloud. Needs a Drime account. |
| Category | Photography |
| Tags | Photo gallery, cloud storage |
| Email | hello@saurabhbansal.dev |
| Website | *leave empty:* the start page is about the iPhone app and has a page for donations |
| Privacy policy | `https://fotos.saurabhbansal.dev/android/privacy/` |

**Full description (4000)**

> Fotos is a photo gallery that backs up to your own Drime account. What is on your phone and what is in the cloud is shown in one timeline.
>
> You need an account at Drime, a storage service of another company. It keeps your photos; the developer of Fotos has no server and never receives them.
>
> BACK UP
> • Photos and videos in full quality, also in the background
> • Choose the folders, and whether only on Wi-Fi or while charging
> • Several phones in one library, each with its own folder
>
> FREE UP SPACE
> • Remove what is safely backed up from your phone. Fotos checks each file in Drime first
> • Bring the originals back at any time
>
> FIND EVERYTHING
> • Search for things, places and text in pictures
> • Group people, if you like. You are asked first
> • All of this is worked out on your phone
>
> KEEP ORDER
> • Albums, favorites, captions, trips and a map
> • Find duplicates and merge them
> • A trash, so that nothing is gone by accident
> • A locked folder that opens with your phone's lock
>
> EDIT
> • Crop, light, color and looks. Every edit can be undone
>
> SHARE
> • Albums with friends and family
> • Report and block are built in
>
> GOOD TO KNOW
> • Files at Drime are not end-to-end encrypted.
> • Connecting an AI assistant is optional and needs a Cloudflare account of your own.
> • Fotos is free software, built on Immich. It has nothing to do with Google, Drime or Immich.

**Release notes, first version (500)**

> The first version of Fotos for Android: one gallery for your phone and your Drime account, with backup, search, people, shared albums and freeing up space.

## Pictures

| Picture | File | Google asks for |
|---|---|---|
| Icon | [graphics/icon-512.png](graphics/icon-512.png) | 512 × 512, PNG, no rounded corners |
| Feature graphic | [graphics/feature-1024x500.png](graphics/feature-1024x500.png) | 1024 × 500, no transparency |
| Phone screenshots | [graphics](graphics), `phone-1` to `phone-5` in this order: timeline, search, a photo, the editor, Free Up Space | 2 to 8, at most twice as high as wide |

The screenshots are real pictures of the app with [free photos](https://unsplash.com/license) without people. Workflow "Emulator", Run workflow, tick "Take the pictures for Google Play instead"; they are in the run's file.
The run also takes the backup page and the library; they are left out because they show the emulator's name and empty tiles.
Make them again with the version that is submitted. No screenshots for tablets: they are optional.

## Content of the app (Play Console, App content)

| Question | Answer |
|---|---|
| Ads | No |
| App access | Restricted, see review.md |
| Target age | 18 and over. Fotos isn't made for children, and this keeps it out of the extra rules for families |
| News, health, finance, government, COVID | No |
| Advertising ID | Not used |
| Account deletion, Data safety | data-safety.md |
| Photo and video permissions, foreground services | permissions.md |

**Age rating** (the questionnaire of IARC), category "All other app types":

| Question | Answer |
|---|---|
| Violence, sexuality, language, drugs, gambling | No |
| Can people interact or exchange content? | **Yes**, shared albums with invited people |
| Can people be blocked or reported? | Yes |
| Does it share the current location with other people? | No |
| Can people buy something in the app? | Yes, tips that unlock nothing |
| Is it a browser or search engine? | No |

**Countries:** all, unless there is a reason not to. **Price:** free; a free app can't be turned into a paid one later. **EU, trader status:** the owner decides; without sales in the app and as a hobby the answer is usually "no trader".

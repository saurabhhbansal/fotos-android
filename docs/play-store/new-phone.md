# Staying signed in on a new phone

From **April 2027** Google Play wants every app with a sign-in to restore it on a new phone without a tap, also apps that sign in at another service ([page](https://support.google.com/googleplay/android-developer/answer/17492799)). Without it,
publishing can be limited. Google wants to describe exceptions "in the coming months".

**How it is meant.** Android's Restore Credentials: while signed in, the app makes a key that Android carries to the new phone, also with `allowBackup="false"`. On the new phone a server checks a signature made with that key and gives out a new
sign-in. It is deleted when signing out. Showing who was signed in ("Welcome back") is enough for Google if the rest needs a step.

**Why it isn't built yet.** Fotos has no server; the sign-in belongs to Drime. Only Drime could check such a key and give out a new access. The access itself must not travel in a backup.

**What is there.** On a new phone, "Sign in with Drime" is two taps in a browser that is already signed in. A phone that joins never backs up by itself: it shows the devices of the library and asks.

**To do**

- [ ] Ask Drime (draft below)
- [ ] Read Google's page again in February 2027. If signing in elsewhere gets an exception, note it here
- [ ] If not: build "Welcome back, …" from a restore key that carries only the name of the account, followed by Drime's page with the address filled in

> Hello, I make Fotos, a photo app that signs in with Drime (OAuth). From April 2027 Google Play asks apps to bring back the sign-in on a new Android phone (Restore Credentials, a kind of passkey). For that, the service that owns the account has to
> register a public key for the signed-in person and later exchange a signature for a new token. Are you planning something like this for your sign-in, or for apps that use it? And can an app fill in the email address on your sign-in page?

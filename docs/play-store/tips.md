# Tips

The owner wants tips from the first version on, through Google Play's billing (31 December 2026). Only the build for the store has them; the APK keeps its link to the website.

- `mobile/lib/drime/tips.dart` and `mobile/lib/widgets/settings/tips_page.dart`, Google's side in `mobile/android/app/src/play/`. The other build gets the empty `src/open/` and no billing library.
- About shows **Support** once Google Play returns at least one of the products below. A tip unlocks nothing, nothing is remembered about it, and there is nothing to restore. The page says so in the words of the iPhone app.
- A tip is used up at once, so that it can be given again. Google pays back what is not used up within three days, so the app also looks at every start for tips that were paid or allowed while it was closed.

## In Play Console

Needs a payments profile first (bank, tax). **From then on Google shows the full address in the store** ([page](https://support.google.com/googleplay/android-developer/answer/13628312)).

Monetize, Products, One-time products. The IDs have to be exactly these and can't be used again after deleting one:

| Product ID | Name | Description | Price, as on the iPhone |
|---|---|---|---|
| `tip_small` | Small Tip | Supports the development | 0.99 |
| `tip_medium` | Medium Tip | Supports the development | 2.99 |
| `tip_large` | Large Tip | Supports the development | 4.99 |
| `tip_huge` | Huge Tip | Supports the development | 9.99 |

- One purchase option each, type "Buy", all countries, switched on. The prices are free to choose: the app shows what Google Play says.
- Products can only be made once a file with the billing permission was uploaded, so upload to the internal test first.
- Add the own account under Settings, License testing: then tips cost nothing. Try there: one tip, the same again, one called off, and "Slow test card" (it has to say that the tip waits, and thank for it later).

Not tried yet: Google's sheet itself. It needs the products, so an account in Play Console.

## Without tips

Leave the products out or switch them off in Play Console: no Support entry, no new build needed. The address stays private only if there is no payments profile either.

## Is Google's billing the right way?

Whether a tip to the developer of the app itself has to go through it isn't said in Google's text. It speaks of tips from one user to a creator, which are free of it only if all of the money arrives and nothing is unlocked
([page](https://support.google.com/googleplay/android-developer/answer/10281818)). Google's billing is the careful reading. Links that lead to another way of paying aren't allowed, not even over several pages
([policy](https://support.google.com/googleplay/android-developer/answer/9858738)). So the app must not call it a donation, and the build for the store doesn't link the website's start page.

Google's billing library has to be renewed: version 9 is accepted until August 2028 ([page](https://developer.android.com/google/play/billing/deprecation-faq)).

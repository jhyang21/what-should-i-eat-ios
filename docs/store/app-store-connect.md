# App Store Connect setup for 1.0

The listing texts, the price, the EU trader status, and Mac and Vision Pro.
Other answers have their own pages: `app-privacy-answers.md`,
`age-rating-answers.md`, `review-notes.md` and `screenshot-plan.md`.

Before you start, run `python -I -B scripts/check_store_submission.py`. It
fails while a text or an answer on this page is missing or not filled in, a
text is over Apple's limit, the name or subtitle differs from
`Config/name.json`, or the app icon is a placeholder. It finds unfinished text
by a few marks such as "TODO", so read every text yourself too. It needs Pillow
(`pip install pillow`). Run it on the commit you submit, and choose the build
that the TestFlight workflow made from that commit: an older build may still
carry the placeholder icon.

## Paste the texts

No fastlane lane uploads the listing: 1.0 is pasted by hand. Each file is
under `fastlane/metadata/`.

| File | Field in App Store Connect |
|---|---|
| `en-US/name.txt` | App Information > Name |
| `en-US/subtitle.txt` | App Information > Subtitle |
| `primary_category.txt` | App Information > Category, primary: Food & Drink |
| `secondary_category.txt` | App Information > Category, secondary: Lifestyle |
| `en-US/privacy_url.txt` | App Privacy > Privacy Policy URL |
| `en-US/promotional_text.txt` | Version page > Promotional Text |
| `en-US/description.txt` | Version page > Description |
| `en-US/keywords.txt` | Version page > Keywords |
| `en-US/support_url.txt` | Version page > Support URL |
| `copyright.txt` | Version page > Copyright |
| `review_information/notes.txt` | Version page > App Review Information > Notes |

- **Copyright** is the rights owner's name after the year the rights were
  obtained, such as "2027 Name". Apple adds the sign.
- **Marketing URL** stays empty. Apple does not mark it required, and there is
  no marketing page.
- **What's New** is not there for the first version. Apple: "This property
  isn't available for the first version of the app but required for all
  subsequent versions." `docs/store/first-release.json` records the first
  version. The repo owner sets it, once, when the app first goes live in the
  App Store, for example `"firstReleasedVersion": "1.0.0"`; until then it
  holds `null`. While it is `null` or the current version, the repo must not
  hold `en-US/release_notes.txt`. After that every version needs one
  (`scripts/tests/test_store_submission.py` fails without it). Add its row
  above when you add the file.
- **Version** is `MARKETING_VERSION` in `project.yml`.
- **Review contact** (name, phone, email) goes in App Store Connect only.

Source:
https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information

## Price

Pricing and Availability > Price: **Free**, with no purchases. This is the
team's default until the repo owner confirms it by writing `free` here.

| Fact | Answer |
|---|---|
| Price | PLACEHOLDER-OWNER: confirm free |

## EU trader status

Apple asks every developer: "Even if you don't distribute apps in the EU,
you'll still need to declare a trader status." It asks when you next submit a
new app. The page names no exception for free apps.

The owner decides; Apple says it "can't determine whether you're a trader".
It lists these signs, among others:
- you earn money from the app, by sales, purchases in it or ads;
- you deal with consumers as a business does, which includes advertising;
- you are registered for VAT;
- you make the app in connection with your trade or profession.

Someone who makes an app as a hobby, with no plan to earn from it, may not be
a trader. This app is free (see Price) and has no ads. The owner weighs the
other facts.

Apple gives no time for its check. Many developers report on its forums that it
took weeks, with the app not on sale in the EU until then, so start it early:
https://developer.apple.com/forums/thread/860906

If you are a **trader**, Apple checks these and shows the address, phone
number and email on the app's page in the EU. An individual may give a P.O.
Box. An organization's address comes from its D-U-N-S record. Apple checks the
phone and email with a code, asks for a current document that proves the name
and address, and asks for payment account details if it has none. To show
another address, such as a P.O. Box, you also need a document that links you to
it, such as a receipt or bill. Every trader must certify that they "only offer
products or services that comply with the applicable rules of EU law".

If you are **not a trader**, you give no contact details, and the app's page
in the EU says that consumer protection rights do not apply to contracts
between you and the buyer.

Facts the owner must supply. This repo is public: for the last four write
`ready` or `not needed`, never the detail itself. For the first two write
`person` or `organization`, and `trader` or `not a trader`. A trader writes
`ready` for the phone number, the email and the documents, and a trader who is
a person for the address too. An organization may write `not needed` for the
address, since it comes from the D-U-N-S record.

| Fact | Answer |
|---|---|
| Seller: a person or an organization | PLACEHOLDER-OWNER: seller type |
| Trader or not a trader | PLACEHOLDER-OWNER: trader status |
| Address to show in the EU | PLACEHOLDER-OWNER: trader address |
| Phone number to show in the EU | PLACEHOLDER-OWNER: trader phone |
| Email to show in the EU | PLACEHOLDER-OWNER: trader email |
| Documents that prove the name and address | PLACEHOLDER-OWNER: trader documents |

Where: Business > Agreements > Compliance > Digital Services Act > Complete
Compliance Requirements (Account Holder or Admin). To change it for this app:
Apps > the app > App Compliance > Digital Services Act > Edit.

Source:
https://developer.apple.com/help/app-store-connect/manage-compliance-information/manage-european-union-digital-services-act-trader-requirements/

## Turn off Mac and Apple Vision Pro

Apple offers an iPhone app on both unless you say no (both pages read
2027-01-01). Nobody has run the app, App Attest or its location step on
either, so turn both off for 1.0. Account Holder, Admin or App Manager:

1. Apps > the app > Pricing and Availability.
2. Under "iPhone and iPad Apps on Apple Silicon Mac", clear "Make this app
   available". Save.
3. Under "iPhone and iPad Apps on Apple Vision Pro", clear "Make this app
   available on Apple Vision Pro". Save.

Turn one on only after a full pass of the app on that device.

Sources:
https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/manage-availability-of-iphone-and-ipad-apps-on-macs-with-apple-silicon/
and
https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/manage-availability-of-iphone-and-ipad-apps-on-apple-vision-pro/

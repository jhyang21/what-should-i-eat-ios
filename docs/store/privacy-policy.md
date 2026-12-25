# What Should I Eat? Privacy Policy

Effective: PLACEHOLDER-OWNER (the date this page goes live)

This policy covers the What Should I Eat? iPhone app ("the app") and the
server it talks to. "We" means PLACEHOLDER-OWNER (the developer's legal
name, as on the App Store).

## The short version

- No account. We never ask for your name, email or phone number.
- No ads and no tracking. We sell nothing and share nothing with data
  brokers or ad networks.
- Your saved meals, history and taste stay on your phone, and so do your
  restrictions, except a halal or kosher search word and the Yelp ID of a
  place in Meals (see below).
- When you look for places, your location and the dish go to our server,
  which asks Yelp for places nearby. We do not keep them.
- Sharing usage data (which dishes the app showed, which buttons you used)
  is off until you turn it on in Settings. Usage data never holds your
  location or anything you typed.
- The app sends a random install ID to check that it is the real app and
  with each place search or lookup, whether or not you share usage data.

## What stays on your phone

The app keeps these in its own database on your phone, and sends none of
them except the two items marked "see 3":

- your diet restrictions, including anything you typed in them (if you
  set halal or kosher, that one word goes with place searches; see 3);
- saved meals and the history of meals you picked (to show a place's
  details, its Yelp ID goes to our server; see 3);
- your taste: which dishes you picked and which you passed;
- where you left off.

If your phone backs up to iCloud, this database is part of that backup,
under Apple's terms. **Settings > Delete everything** erases all of it
from the phone.

## What leaves your phone

### 1. An install ID

The first time it opens, the app makes a random ID for this install. It
is not your name, your Apple ID, your device's advertising ID or any
other ID from Apple.

The app needs this ID to work. It sends it when it sets up App Attest (see
5), which starts when you open the app, and with each place search or
lookup, so the server can check requests and limit how many one install makes. This
happens whether or not you share usage data. The app also sends the ID with
usage data, but only while sharing is on.

Our server never stores or logs the ID itself. It stores only a scrambled
form (a keyed hash, HMAC-SHA256) that cannot be turned back into the ID,
and its request logs hold the first 12 characters of that form (see 6).

**Delete everything** makes a new install ID, and the app then makes a
new App Attest key, so nothing sent before can be tied to what is sent
after.

### 2. Usage data (only if you turn it on)

Sharing usage data is off when you install the app. Until you turn it on,
the app keeps no usage records and sends none, and it does not send the
install ID for this purpose.

To turn it on, open **Settings** and turn on **Share usage data**.
**What's shared** in Settings lists every kind of record.

With sharing on, the app sends short records of what happened, for
example: a pick started, a question answered or skipped, a dish shown,
picked or passed, places shown, directions opened, a meal saved. Each
record holds only fixed choices, small numbers, a time, the app version
and, where relevant, the ID of a dish from the app's own list.

A usage record never holds your location, a place name, a search word or
anything you typed.

We use usage data only to learn whether the app helps people decide, and
to fix what does not work.

To stop, turn off **Share usage data**. The app then deletes any records
it has not sent yet, records no more and sends no more. Records already on
our server stay there until they are deleted after 180 days (see "How long
we keep data"). Place searches, lookups of saved places and App Attest still
send the install ID.

### 3. Your location, when you look for places

The app asks for your location only when you tap **I'm having this**, and
only while you use the app. It reads your location once per search,
rounds it to four decimal places (about 11 metres), and sends it with the dish's search words
(and the word "halal" or "kosher", if you set that restriction) to our
server. Our server sends the location and words to Yelp to find places
nearby, and returns the results to the app.

For a place in your saved meals and history, the app keeps only its Yelp or
Apple Maps ID, not its name or address. To show those, it asks Apple Maps,
or sends the Yelp ID to our server, which asks Yelp for the place's details.

Our server does not store or log your location, the search words or those
place IDs.

If you do not allow location, you can type a city, ZIP code or address
instead. Apple turns that text into a point on the map; we never receive
the text, only the point, which is then used as above.

If Yelp cannot answer, the app searches Apple Maps from your phone
instead. That search goes to Apple, not to us.

### 4. Network address

Every request to our server carries your phone's network (IP) address,
as every internet request does. Our code keeps only a scrambled form of
it, to limit how many requests come from one address. Our hosting
provider's logs may hold the address itself for a short time (see 6).

### 5. App Attest

The app uses Apple's App Attest so our server can check that requests come
from the real app. Apple confirms a key made on your phone; our server
keeps that key's public half, tied to the scrambled install ID.

### 6. Request logs

Our server writes log lines for each request, to find faults and abuse:
the first 12 characters of the scrambled install ID, what kind of request
it was, whether it worked, how long it took, and counts such as how many
places came back. They never hold your location, search words, a place ID,
the install ID itself or your network address.

Our hosting provider also keeps its own log of each request. It may hold
your network address, the country and city that address points to, and the
app and iOS version. We cannot turn that log off.

## Who else receives data

- **Yelp** receives the search location and search words, and the ID of a
  place to look up, from our server (not from your phone), with no install ID and no network address of
  yours. Yelp's use of them is covered by Yelp's privacy policy:
  https://terms.yelp.com/privacy/en_us
- **Apple** provides maps, the place search fallback, the typed-place
  lookup, directions and App Attest. Apple's privacy policy applies:
  https://www.apple.com/legal/privacy/
- **Our hosting provider** (Supabase) runs our server and database for us
  and processes data only to run them.

We do not sell data. We do not share data for advertising. Anyone who
receives data from us to run the service must protect it at least as well
as this policy does.

## How long we keep data

| Data | Kept |
|---|---|
| Usage records | 180 days from the time on your phone, then deleted |
| Rate-limit counts (scrambled install ID or network address) | 2 days |
| App Attest key record (public key, scrambled install ID) | while the service runs |
| Request logs, ours and the hosting provider's (see 6) | set by the provider's plan, at most 90 days |
| Location, search words and looked-up place IDs | not kept |

## Your choices

- **Share usage data, or stop:** Settings > Share usage data. It is off
  until you turn it on.
- **Stop location:** decline the request, or turn it off later in the
  iPhone's Settings app. You can still type a place.
- **Erase your data:** Settings > Delete everything erases everything on
  the phone and makes a new install ID. It keeps your choice about sharing
  usage data. Deleting the app also erases everything, that choice too.
  (The App Attest key stays in the iPhone's keychain, which outlives the
  app, but a new install never uses it again.)
- **Data on our server:** we never know who you are, so we cannot look up
  your records by name or email. After Delete everything, nothing new links
  to your old records, and they are deleted on the schedule above. If you
  have a question or a request, write to us at the address below.

## Children

The app is not made for children, and we do not knowingly collect data
from children under 13.

## Changes

If we change this policy, we will post the new version here and change
the date at the top.

## Contact

PLACEHOLDER-OWNER: contact email address.

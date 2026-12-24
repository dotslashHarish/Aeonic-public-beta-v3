# Aeonic public beta v3

A student budget app for iPhone. There is no personal data, key or bank session inside: everyone connects their own bank,
and the data stays on their iPhone.

## Start here
1. [Put the app on your iPhone](#put-it-on-your-iphone)
2. [Link your bank](ENABLE_BANKING_SETUP.md): a step-by-step guide, about 10 minutes, once. The app has a shorter version built in.

No bank in Europe, or just looking around? On the first screen choose **Import a bank or Wise CSV** or **Start empty**. CSV exports are read in the formats of Sparkasse, Volksbank, Deutsche Bank, Commerzbank, DKB, ING, comdirect, N26, Revolut and Wise.

## New in v3
- **Overview:** your balance and what you can spend a day, at a glance.
- **Regular payments:** rent, subscriptions and other bills Aeonic recognises, and when they're due next.
- **Trends and comparisons:** how your spending changes from month to month, and category by category.
- **Groups:** split bills with flatmates or on a trip, see who owes what, and note repayments. You start without any groups,
  and Aeonic never picks one for you.
- **Animations:** always, once or never, in Settings.

## New in 3.1
- **Groups show both sides:** split a payment and it shows up for your friends, and theirs for you. The first time you split in a
  group that isn't shared yet, Aeonic offers to send the link, and a group says who can't see it.
- **Dictation:** a microphone on the typing fields. Speech becomes text on your iPhone.
- **Your data is safer:** copies of the last 7 days, and a copy that stays on your iPhone if you delete the app and comes back when
  you install it again. Turn that off in **Settings → Storage and offload**.
- **Google Drive backup:** encrypted with your own password, in your own Google Drive.
- **CSV import** reads more bank files and skips payments your bank connection already brought in.
- Clearer names, categories and month comparisons, and a shorter Settings page.

## Share a group with friends
1. In **Groups**, make a group and open it. Tap **Invite friends**, then **Make the link**, and send it.
2. Friends with Aeonic open the link and choose to open it in Aeonic, or go to **Groups → Join with a link**. Friends without it can use the
   web page: no app, no account.
3. Tap any payment in **Transactions**, then **Split with friends**, and choose the group. Everyone sees the store, category, date,
   amount and their part. It arrives by itself, and their part counts as their own spending.

This keeps track of who owes what. It doesn't move any money: pay each other back as usual, then note it in the group.
Whoever has the link can see and change that group, so only send it to people in it.

## Put it on your iPhone
You need a Mac with Xcode, and an iPhone (or the Simulator) with iOS 26 or later.
1. Download this project (**Code → Download ZIP**) and open `Aeonic-public-beta-v3.xcodeproj`.
2. Click the project → **Build Settings**, search for `APP_ID`, and change `local.sprout.public` to something of your own,
   such as `com.yourname.aeonic`. The app, widgets, shared group and background sync all follow it.
3. Under **Signing & Capabilities**, choose your Team for both **Aeonic** and **AeonicWidget**. A free Apple ID works; the app
   then needs to be installed again every 7 days.
4. Connect your iPhone, choose it at the top of Xcode and press ▶.
5. Open the app and tap **Link my bank**.

**Updating from an earlier beta?** Keep the same `APP_ID` and Team, and your data stays.

Optional Google Drive backup: Settings → **Back up to Google Drive** lists the steps.

## Your privacy
- Your bank key is kept in the iPhone's Keychain. Your payments are kept in the app, on your iPhone.
- A copy of your data stays in the Keychain if you delete Aeonic. To remove it too, use **Erase everything** in Settings first.
- Your bank data never goes to a server of ours. Aeonic talks to Enable Banking, and to an online AI or your own Google account
  only if you set that up yourself.
- Groups you share go through a small server, encrypted on your iPhone first. Only the link opens them, so the server can't read
  names, bills or amounts. Groups you don't share stay on your iPhone.
- Never share or commit your `.pem` file or a backup: they hold your key or your data.

## The old names
The app used to be called Sprout, then Autarkic. A few hidden names still say so on purpose (`APP_ID`, the saved data file and the
backup format), so an update keeps your data and old backups still open.

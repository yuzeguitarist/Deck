# Deck Privacy Policy

Version 2026-12-28.1. Effective when Deck first releases the daily summaries described in Section 6.2.

This policy explains what personal information is processed when you use Deck, Deck for iPhone and iPad,
the Deck Services and the Website, who processes it, and what your rights are. It is a notice, not a
contract. Where your consent is needed, it is asked for at the feature concerned.

Statements about Deck describe version 1.4.8 and later, and statements about Deck for iPhone and iPad
describe version 1.0 and later, unless they say otherwise.

## 1. Who we are

1.1 Deck and Deck for iPhone and iPad are developed and published by Yuze Pan ("**we**", "**us**"), an
individual based in mainland China. For the personal information described in Sections 6 and 7 we are the
controller, or the personal information handler, under the law that applies.

1.2 For anything about this policy or your personal information, write to <privacy@deckclip.app>.

1.3 In this policy:

"**Deck**" means the Deck application for macOS and the DeckClip command-line tool and MCP server, in
the compiled versions that we publish.

"**Deck for iPhone and iPad**" means the app that we publish in the App Store under the name Deck
Clipboard, with its keyboard, widgets and extensions. Section 5 describes it. Sections 3 and 4
describe Deck on the Mac.

"**Deck Services**" means the online services that we operate for Deck: the update service and the
diagnostics service.

"**Website**" means the public pages at <https://deckclip.app> and the forms and the plugin catalog
offered there.

## 2. Summary

- Deck keeps your clipboard history on your Mac. Deck does not upload it to us.
- Deck contacts our update service automatically. The checks carry no identifier of your installation
  and no clipboard content.
- Diagnostics are off unless you turn them on.
- We do not collect personal information through Deck for iPhone and iPad. Section 5 describes the
  information that it stores on your device, including through its keyboard, and the information that it
  transfers to your other devices, to iCloud and, through your Mac, to the AI provider that you have set
  up.
- Some features of Deck send content from your Mac to services and devices that we do not operate:
  link previews, which are on by default, and AI features, sharing and, in versions of Deck that offer it,
  sync, which you set up. Section 4 lists them. We do not receive that content.
- The Website counts visits without storing anything in your browser.
- Feedback that you send through the Website is published.
- We do not show advertising, and we do not sell personal information.

## 3. What Deck stores on your Mac

3.1 Deck stores your clipboard history and the files that belong to it in its storage folder, which is
`~/Library/Application Support/Deck` unless you choose another. It keeps your AI conversations, logs
and local diagnostic reports under `~/Library/Application Support/Deck`, your settings in the macOS
preferences system, secrets in the macOS Keychain, the plugins that you install in `~/.deck/scripts`,
and downloaded updates in `~/Library/Caches/Deck`. We receive none of this, except what you send us as
Sections 6 and 7 describe.

3.2 Deck does not encrypt your history unless you turn on Biometric Protection. With Biometric
Protection on, Deck encrypts the content of history items with a key kept in the macOS Keychain. Some
details of each item stay unencrypted, including its type, its time, its size, an identifier derived
from its content, and the location of the app that it came from. Deck encrypts the memories and notes
of its AI features separately. Deck does not encrypt files received from other devices, AI
conversations, logs, local diagnostic reports, exports that you make, or backups made before you
turned Biometric Protection on.

3.3 Deck keeps the API keys of your AI accounts in the macOS Keychain, and the last four characters of
each key in its settings so that it can show which key is in use. If you sign in with ChatGPT, Deck
keeps the sign-in tokens, and an API key exchanged for them if one was issued, in a file in its data
folder. The file is not encrypted and has owner-only permissions. DeckClip uses a token file of its own
with the same permissions.

3.4 When Deck asks for Touch ID or your password, macOS performs the check and tells Deck only whether
it succeeded. Deck never receives biometric data. Deck uses the Accessibility permission on your Mac to
paste, to read the title of the front window, and to record the file and position that a copy came
from in the code editors that it supports. An export of your history can contain that location.

3.5 Deck deletes its logs after about seven days and files received over LAN sharing after about 30
days. You can delete items, clear your history and export it at any time. Removing the app does not
remove the data described in this Section 3.

## 4. What Deck sends to others

The features in this section send information from your Mac directly to services and devices that we do
not operate. We do not receive it. A service on the internet normally sees the IP address of the
connection that it receives, and handles what it receives under its own terms and privacy policy.

4.1 **Link previews (on by default).** When you copy a link, and when Deck shows a link, Deck requests
the page from the website concerned to read its title, description and image, and requests images that
the page refers to from the servers that host them. For the site's icon it sends the host name in the
link, including the name of a host on your own network, to Google and, if needed, to DuckDuckGo. For
Apple Music and Apple Podcasts links it also queries Apple's iTunes lookup service, with the country in
the link or of your Mac's region setting. You can turn link previews off in Settings › Privacy &
Security, which stops these requests. In versions before 1.4.8, showing a link in the list layout or
opening its QR code could still request the site's icon or the page while the setting was off.

4.2 **AI features (off until you add an account).** An AI request can be answered by a model that runs
on your Mac, by an AI model provider that you set up, or by a command-line tool of another company. When
a provider answers, Deck sends to it, at the address that you set, what the feature needs: your messages
and attachments, Deck's instructions to the model, the memories and notes that Deck has saved for the AI
feature, and the results of the tools that the model uses. Tool results can include the text of
clipboard items with their source app, time, title and tags, and the contents of files in folders that
you attach. Deck also asks the provider for its list of models and, to answer faster, opens a connection
to the provider when you start typing. In addition:

(a) where the model and the feature that you use support Deck's web tools, the model can search and read
the web without asking you first, even if it runs on your Mac. Deck then sends the search terms to Exa
(`mcp.exa.ai`) and requests the pages concerned from their websites;

(b) if you sign in with ChatGPT, you sign in on OpenAI's website, and Deck sends your requests to
OpenAI together with your account identifier, a session identifier, the versions of Deck and macOS and
the processor type of your Mac;

(c) if you use Claude Code, Cursor or Antigravity through Deck, Deck starts the tool that is installed
on your Mac, and that tool connects to its own provider. If you ask Deck to install one of these tools,
Deck runs the installer that its maker publishes;

(d) a rule that you set up to run an AI action processes the item that triggered it, automatically,
each time the rule applies, and sends it to the provider if one answers; and

(e) if you connect another AI application to Deck through DeckClip, that application can read, search
and add to your history, and handles what it reads itself.

4.3 **Sharing, and sync in versions of Deck that offer it (off until you turn them on).**

(a) *LAN sharing.* Deck announces your Mac on the local network with its name, a device identifier,
the Deck version and whether Biometric Protection is on, and sends the items that you share to the
devices that you choose. macOS encrypts the connection to a device found on the network. **When you
connect by entering an address, Deck sends items to that address, wherever it is, without transport
encryption, and encrypts their content only while Biometric Protection is on.**

(b) *Nearby sync, in versions of Deck that offer it.* Deck sends your history to your other devices over
the local network or Bluetooth, and encrypts it before it is sent.

(c) *iCloud sync, in versions of Deck that offer it.* Deck encrypts your history on your Mac and stores
it in your private iCloud database, and registers with Apple's push notification service. Apple stores
the encrypted history under its iCloud terms. It can see technical details of each record, such as its
size and time, and one unencrypted record that holds the hashed names of the keys and the key option
that you chose. Depending on that option, the key is kept in your iCloud Keychain or only on your
devices.

(d) *Deck AI on iPhone, in versions of Deck that offer it.* Questions and answers travel between your
iPhone and your Mac over a nearby connection or through your private iCloud database, and your Mac
answers them as Section 4.2 describes.

(e) *Earlier versions.* Deck versions 1.4.0 to 1.4.7 also offered sync with iOS Shortcuts over the local
network. A pairing code controlled access, and the traffic was not encrypted.

4.4 **Plugins.** A script plugin that you have allowed to use the network can send the text that it
processes to any public web server that its author chose. Deck downloads a plugin that you install from
the address in the install link, which for plugins listed on the Website is GitHub.

4.5 **Updates from GitHub.** If our update service cannot be reached, Deck contacts GitHub directly.

4.6 **Sharing through macOS.** When you share an item through the macOS share menu, macOS hands it to
the app or service that you choose.

## 5. Deck for iPhone and iPad

5.1 **Information we collect.** We do not collect personal information through Deck for iPhone and iPad.
It requires no account with us, contains no analytics, advertising or tracking code, whether ours or
that of a third party, and connects to no server that we operate. If you write to us or use the Website,
Section 7 applies. Apple operates the App Store and processes your purchase under its own terms and
privacy policy. Apple provides us with sales reports and, if you have chosen in the settings of your
device to share analytics with app developers, with crash reports and usage statistics, in each case in
a form that, according to Apple, does not identify you. Except for feedback that you send as described
in Section 5.8, we do not receive the information described in this Section 5 and therefore do not share
it with third parties. The app transfers information only as described in Sections 5.5, 5.6 and 5.8.

5.2 **Information stored on your device.** Deck for iPhone and iPad stores the following information on
your device:

(a) the items that you save, including text, links, pictures and files, with their titles, tags and
times, the device on which they were saved, text that Deck on your Mac recognized in pictures and, where
available, the app from which they came;

(b) your settings, and the names and types of the devices with which you sync;

(c) for Deck AI, technical identifiers, times and states of your requests and the models and related
settings that your Mac makes available;

(d) the information that the keyboard learns as described in Section 5.4; and

(e) encryption keys and technical identifiers of your devices, in the keychain of the device.

The app uses this information only to provide its functions to you. If your device has a passcode, iOS
or iPadOS keeps the files of the app encrypted after the device starts until you first unlock it.
Backups of your device can include the information described in (a) to (c). The app excludes the
information described in (d) from backups.

5.3 **Access to the clipboard.** Deck for iPhone and iPad reads the content of the clipboard only in the
following cases:

(a) when you paste into it;

(b) when you use Save to Deck in Control Center or on the Action button, or when a link opened by you or
by another app instructs it to save the clipboard; and

(c) if you have turned on Save What You Copy, which is off by default, when you open the app and, if you
have allowed Full Access, while its keyboard is displayed.

When you open the app, it also checks whether the clipboard has changed and which types of content it
holds, without reading the content.

5.4 **Keyboard and Personal Learning.** The keyboard contains no network code and does not require Full
Access.

(a) *Scope.* Personal Learning is on by default. While it is on, the keyboard stores words and short
phrases that you type or select, the suggestions that you accept or reject, and the order in which words
follow one another, which can include up to two characters that precede the insertion point. This
information is used only to improve the suggestions and corrections of the keyboard.

(b) *Exclusions.* The keyboard does not learn in input fields that are designated for passwords,
one-time codes, user names, payment cards, e-mail addresses, web addresses, telephone numbers, dates of
birth, street addresses or postal codes. It discards numbers, text that contains four or more digits,
e-mail addresses, web addresses and text that has the form of an identity document number, a payment
card number or a key. These exclusions are applied automatically, and we do not guarantee that they
recognize all sensitive information.

(c) *Storage and transfer.* If you have not allowed Full Access, the information remains in the storage
of the keyboard on that device. If you have allowed Full Access, the app also stores it on that device
and, where sync is on, transfers learned words and typing habits in encrypted form to your other iPhone
and iPad devices as described in Section 5.5. We do not receive this information.

(d) *Control.* You can turn off Personal Learning and clear the information that it has stored at any
time in the keyboard settings of the app. Where sync is on, clearing takes effect on your other iPhone
and iPad devices when they next connect.

5.5 **Sync (off by default).** If you turn on sync, Deck for iPhone and iPad synchronizes your items and
tags, the names and types of your devices, the requests and answers of Deck AI, the models, the related
settings and the titles and times of recent conversations that your Mac makes available for Deck AI, and
the information described in Section 5.4(c) between your devices by the following means:

(a) *iCloud (the setting iCloud Sync).* The information is encrypted on your device and stored in your
private iCloud database. iCloud is provided by Apple or, for Apple Accounts in mainland China, by the
local operator named in the iCloud terms. The provider stores the information under those terms. It can
see technical details of the records, such as their number, approximate size and time, and one
unencrypted record that holds the hashed names of the keys and the key option that you chose, but not
the encrypted content. The app registers with Apple's push notification service in order to learn of
changes. Depending on the key option, the key is kept in your iCloud Keychain or only on your devices.

(b) *Nearby devices (the setting Nearby Devices).* The information is encrypted and transferred directly
to your other devices over the local network or Bluetooth.

5.6 **Deck AI.** Deck AI on iPhone and iPad is available only if you have added an AI account on your
Mac and turned on Use Deck AI on iPhone in the settings of Deck on that Mac. Deck for iPhone and iPad
does not itself connect to any AI provider.

(a) Your question and the items that you attach are transferred in encrypted form to your Mac by the
means described in Section 5.5. **Your Mac then sends your question, the items that you attach and the
other information described in Section 4.2, which can include other items of your history, to the AI
provider that you have set up on that Mac.**

(b) You select that provider. It does not process information on our behalf, and it handles the
information that it receives under its own terms and privacy policy. We do not control how it protects
that information and give no assurance in that respect. Review its terms and privacy policy before you
use Deck AI.

(c) You can stop this processing at any time by turning off Use Deck AI on iPhone in the settings of
Deck on your Mac. Conversations are stored on your Mac. While Deck runs on your Mac with iCloud sync on,
it deletes from iCloud, about once a day, the requests and answers that are more than 24 hours old.

5.7 **System permissions.** Deck for iPhone and iPad uses the camera only to scan a pairing code or to
take a photo that you attach in Deck AI, uses the local network and Bluetooth only to connect and
synchronize your devices, and displays notifications only for Deck AI. It receives only the photos and
files that you select. Photos and files that you attach in Deck AI are saved as items. If you turn on
the app lock, iOS or iPadOS verifies your face, fingerprint or passcode and informs the app only whether
the verification succeeded. The app does not receive biometric data. The app lock applies to the app
only. The keyboard and the widgets continue to show items.

5.8 **Links, translation, sharing and feedback.** Deck for iPhone and iPad displays links without
connecting to the websites concerned. When you open a link or an address, share an item or use a
shortcut, iOS or iPadOS passes the content concerned to the app or service that you select. When you
translate an item, the app passes its text to the translation feature of iOS or iPadOS. Unless the
languages concerned have been downloaded to your device, that feature may send the text to Apple, which
handles it under its own privacy policy. If you open the feedback form of the Website from the app, the
address of the page contains the version of iOS or iPadOS, the model of your device and the version of
the app, and the form is filled in with them. **These details are published with your feedback unless
you change them before you submit the form.** Section 7 applies to the Website and the form.

5.9 **Retention and deletion.** The information described in this Section 5 is kept until you delete it,
unless this Section states otherwise.

(a) You can delete individual items, or all items by choosing Delete All Clips in the settings of the
app. Where sync is on, the deletion also applies to your other devices and to iCloud. So that your other
devices can apply the deletion, a record of it is kept in iCloud in encrypted form and is also kept on
your devices. If iCloud sync is turned on for at least one of your devices, that device deletes the
record from iCloud after about 90 days. The record contains an identifier derived from the content of
the item, but not the content itself.

(b) Removing the app deletes its files from that device. Encryption keys and technical identifiers can
remain in the keychain of the device and in your iCloud Keychain. Removing the app does not delete the
information stored in your iCloud database, which you can delete in the iCloud settings of your device.

(c) Where processing depends on a feature that you have turned on, turning off the feature ends that
processing with effect from that time. Turning off sync does not delete information that is already
stored in iCloud or on your other devices.

(d) We hold no copy of this information and therefore cannot access, restore or delete it on your
behalf.

## 6. What we receive through Deck

6.1 **Update service (always on).** Deck checks for updates when it starts, at set times of the day
and when you ask, and downloads an update when you choose to install it. These requests go to our
update service, which runs on Cloudflare and passes them on to GitHub. A check contains no identifier
of your installation, no version number and no clipboard content. A download names the release that is
requested. To limit abuse, the service counts downloads of the installer and visits to release pages
by IP address, and stores the IP address with the date and the count until the day ends. It does not
count update checks. Cloudflare processes your IP address to deliver each response and keeps technical
logs of requests.

6.2 **Diagnostics (off by default).** Deck keeps your Share Analytics Data setting when you update.
If sharing was on before the update, Deck automatically sends the daily summaries described here.
While sharing is on, you can use Preview to inspect the reports on your Mac. Deck aggregates the
following information on your Mac.

(a) the reporting day, Deck version and build, macOS version, processor architecture, a random
identifier for the report and a random identifier that links reports from this installation until
you turn sharing off and on again,

(b) counts, outcomes and duration ranges for startup and process renewal, opening the panel, capturing
and saving items, pasting, searches by mode, text recognition, plugin runs, AI replies, sync and
update checks,

(c) counts of runs and interruptions, resource samples, peak sampled memory use, memory pressure
events, CPU and awake time, disk reads and writes and wakeups,

(d) counts of warnings and errors by severity, Deck source filename, line and, where available,
numeric error code, and

(e) Deck's effective Accessibility access, the result of the Input Monitoring permission check,
whether history encryption is enabled, and counts, outcomes and duration ranges for enabling
shortcut monitoring, accessing the history key in the Keychain, preparing the history database
(including whether Deck corrected encryption flags),
changing its encryption, reading it for export and preparing an encrypted backup for recovery.

Diagnostics does not request any permissions or read the Keychain on its own. The summaries
exclude keystrokes, keys, Keychain item contents and account names, clipboard content, search terms, conversations,
the names of apps and plugins you use, file paths, log messages, individual event times, the name
of your Mac, your language and your time zone. A run can be marked interrupted if you force quit Deck.

The reporting day ends at 15:00 local time. Deck starts a separate summary when it observes a change
in the build, system version, these permissions or the history encryption setting.
It sends completed reports to our diagnostics service at that time or on startup. If delivery fails,
Deck retries on those occasions for up to seven days after the reporting day ends. It discards expired
reports when it next processes them. Turning sharing off stops collection and removes unsent reports.
It does not recall reports already sent.

In versions 1.4.8 and 1.4.9, sharing sends daily reports with a random installation identifier,
app identifier, Deck version and build, macOS version, language, time zone, reporting times, upload
trigger, memory samples and selected log files' names, dates, sizes and filtered entries. In 1.4.8
those entries can include warning, error and crash messages with paths, links or other text from the
operation that failed, even after filtering. In 1.4.9 Deck limits each entry to the time, severity,
source location and optional numeric code. You can turn sharing off in those versions too.

We use diagnostics to find and fix defects and assess performance and feature use. Cloudflare stores
each report and deletes it about seven days after upload. Cloudflare processes your IP address to
handle the request. Our service does not add it to the report.

## 7. What we receive through the Website and otherwise

7.1 **Analytics.** The Website records page views, arrivals on the Website, and clicks on download and
support links. It stores nothing in your browser for this and sets no cookies. For each event our
analytics service, which runs on Cloudflare, receives the path of the page, your language, and the site
or campaign that brought you to the Website. From your IP address and your browser's user-agent string
it computes, with a key that it replaces every day, a number that tells one visitor from another during
that day. It stores that number with the event, the time and your country as derived from your IP
address. It does not store your IP address or the user-agent string. Each day, by Coordinated Universal
Time, has a key of its own. When the day is over, the service deletes that day's key from its database:
at the next event that it receives, or at its daily clean-up at the latest. Recovery copies that
Cloudflare keeps of the database can hold the key for Cloudflare's recovery period. After that the
number can no longer be computed again from your IP address. The events of a day that carry the same
number stay grouped. To limit abuse, the service also keeps a keyed, one-way form of your IP address for
about two minutes. We use this information to understand how the Website is found and used.

7.2 **Hosting.** Vercel, which hosts the Website, receives your IP address and browser details with
each request, as any web host does, and keeps technical logs under its own policy.

7.3 **Survey.** If you answer a survey, we store your answers, your name and e-mail address if you
give them, your browser's user-agent string and your country. Survey answers are not published.

7.4 **Feedback form.** **If your submission succeeds, the feedback form on the Website creates a
public issue in our repository on GitHub. The issue shows your feedback and, as far as the form
contains them, your name, the name of your Mac, its model, the versions of macOS and Deck, your
language and time zone, the date, and your e-mail address unless you choose to keep it private. That
choice covers only the e-mail field: contact details that you type into the feedback text appear in
the public issue.** When you open the form from Deck, Deck fills in the device details through the
address of the page, and the form shows them folded; you can open and change them before you submit.
If you keep your e-mail address private, we store it in encrypted form, with a one-way hash of it, your
name and a link to the issue, so that we can reply to you.

7.5 **Protection against abuse.** The survey and feedback forms use Cloudflare Turnstile. It runs in
your browser, and our server sends its result and your IP address to Cloudflare for verification.

7.6 **Plugin pages and other requests to third parties.** On the plugin pages your browser requests
download counts and plugin files directly from GitHub, which sees your IP address. The page for
submitting a plugin may keep your draft in the session storage of that browser tab, and clears it when
it prepares your submission. Opening the link that it prepares sends the proposal to GitHub; if the
proposal is too long for a link, the link carries only its title, and you paste the proposal into
GitHub's form yourself. Posting the issue there makes it public under your GitHub account. The page at
`/site-integrations/backlinklog` loads an image from backlinklog.com. Apart from this and Cloudflare
Turnstile, the Website loads nothing from other parties.

7.7 **E-mail.** If you write to us, we receive your e-mail address and whatever you send. When you
choose e-mail feedback in Deck, Deck prepares a message that contains the name of your Mac, its model,
the versions of macOS and Deck, your language and your time zone, which you can edit before you send
it.

7.8 **GitHub.** Issues, pull requests, comments and contributor agreement signatures in our
repositories are public and are handled by GitHub under its privacy statement.

7.9 **Payments.** If you support the development of Deck, the payment service that you use handles
your payment. Depending on the service, we may see your display name, the amount and a message that
you include.

## 8. Why we process personal information, and on what basis

| Processing | Purpose | Basis |
|---|---|---|
| Update service | Deliver updates; limit abuse | Necessary to provide the service that you request; our legitimate interest in keeping it available |
| Diagnostics | Find and fix defects and assess performance and feature use | Your consent, given by turning the setting on |
| Website analytics | Understand how the Website is found and used | Our legitimate interest in measuring use of the Website with the limited information in Section 7.1 |
| Survey | Learn what users need | Your consent, given by submitting |
| Feedback form | Receive, publish and answer feedback | Your consent, given in the form |
| Abuse protection | Keep forms and services usable | Our legitimate interest in security, and our legal duty to keep services secure |
| E-mail and GitHub | Answer you; run the project | Steps taken at your request; our legitimate interest in running the project |

Legitimate interest is a basis under the EU and UK General Data Protection Regulations. Under the
Personal Information Protection Law of China we rely on your consent, on what is necessary to provide
the service that you request, and on our legal duties.

Diagnostics, surveys, feedback and e-mail are voluntary. If you do not fill in a field that a form
requires, the form cannot be sent. Where we rely on consent, you can withdraw it at any time: for
diagnostics by turning the setting off, and otherwise by writing to us. Withdrawal does not affect what
was done before.

We do not use personal information for automated decisions that have legal or similarly significant
effects, and we do not use it for advertising.

## 9. Who else processes it

9.1 We use these providers to run the Deck Services and the Website. They process personal information
on our behalf, and for some services also for their own purposes under their own privacy policies:

| Provider | Role | Privacy policy |
|---|---|---|
| Cloudflare, Inc. | Runs the update, diagnostics, analytics, survey and feedback services and stores their data; Turnstile; routes our e-mail | <https://www.cloudflare.com/privacypolicy/> |
| Vercel Inc. | Hosts the Website | <https://vercel.com/legal/privacy-policy> |
| GitHub, Inc. | Hosts releases, the repositories and public issues, under its own privacy statement | <https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement> |
| E-mail service providers | Carry and store e-mail | Their own policies |

9.2 We do not sell personal information, and we do not share it for advertising. We disclose it only
to these providers, where you ask us to or have made it public yourself, and where the law requires it.

## 10. Where it is processed

10.1 We are based in mainland China. The providers in Section 9 process and store information in the
United States and in the other countries where they operate. The information described in Sections 6
and 7 goes from your device directly to their servers, so, depending on where you and those servers
are, it is processed outside the country where you live, in places whose data-protection laws may
differ from yours.

10.2 If you are in mainland China, turning on diagnostics, answering a survey or sending feedback sends
the information described in Sections 6.2, 7.3 and 7.4 to the providers named in Section 9, outside
mainland China, for the purposes in Section 8. These features are optional. Use them only if you agree
to that. You can exercise your rights through us, or directly with those providers as their privacy
policies describe.

## 11. How long we keep it

| Information | Kept for |
|---|---|
| Download counts by IP address (update service) | Until the day ends, at most one day |
| Diagnostic reports | About 7 days |
| Website analytics events | 13 months. Section 7.1 describes the daily keys |
| Survey answers | 24 months |
| Private contact details for feedback | 24 months |
| E-mail | Until your request is dealt with and any period for which the law requires us to keep it has ended |
| Technical logs kept by our providers | As long as the provider and our account settings provide |

After an entry is deleted, recovery copies that Cloudflare keeps of the storage concerned can hold it
for Cloudflare's recovery period. A public issue on GitHub stays public until it is deleted there, and
copies that others have made may remain.

## 12. Your rights

12.1 Depending on the law that applies to you, you have the right to know what personal information we
hold about you, to obtain a copy, to have it corrected or deleted, to restrict or object to its
processing, to withdraw consent, to receive it in a portable form, and to have this policy explained to
you.

12.2 To exercise a right, write to <privacy@deckclip.app> and say which service and roughly which dates
are concerned. To help us find diagnostic reports, send us the random identifier shown by running
`defaults read com.yuzeguitar.Deck diagnosticsClientId` in Terminal. For daily summaries, Deck
keeps the most recent identifier after you turn sharing off and replaces it when you turn it on again.
If you have the identifier for an earlier period, include it for reports from that period. We ask only
for what we need to confirm that the request is yours. We answer within the time that the law allows,
and in any case within 30 days.

12.3 You also have the right to complain to the data-protection authority of the place where you live
or work, and to go to court.

## 13. Children

Deck, Deck for iPhone and iPad and the Website are not directed to children under 14, or under the age at
which the law of your country lets a child consent to the processing of personal information, if that is
higher. We do not knowingly collect personal information from them. If you believe that a child has sent
us personal information, write to us and we will delete what we hold.

## 14. Security

We protect the personal information that we hold by limiting access to it and by the security measures
of our providers. Requests to the Deck Services and the Website are encrypted in transit. No system is
completely secure.

## 15. Browser signals

The Website does not change what it records in response to a "Do Not Track" signal. We do not sell
personal information and do not share it for cross-context behavioral advertising.

## 16. Changes to this policy

We may change this policy by publishing a new version on the Website and in the repository, with a new
version number and effective date. If a change is significant, we will draw attention to it there before
it takes effect. Where the law requires your consent to a change, we will ask for it.

## 17. Language

This policy is written in English. If a translation differs from the English text, the English text
applies to the extent permitted by applicable law.

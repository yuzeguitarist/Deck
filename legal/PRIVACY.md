# Deck Privacy Policy

Version 2.0. Effective 10 December 2026.

This policy explains what personal information is processed when you use Deck, the Deck Services and
the Website, who processes it, and what your rights are. It is a notice, not a contract. Where your
consent is needed, it is asked for at the feature concerned.

Statements about Deck describe version 1.4.8 and later, unless they say otherwise.

## 1. Who we are

1.1 Deck is developed and published by Yuze Pan ("**we**", "**us**"), an individual based in
mainland China. For the personal information described in Sections 5 and 6 we are the controller, or
the personal information handler, under the law that applies.

1.2 For anything about this policy or your personal information, write to <privacy@deckclip.app>.

1.3 In this policy:

"**Deck**" means the Deck application for macOS and the DeckClip command-line tool and MCP server, in
the compiled versions that we publish.

"**Deck Services**" means the online services that we operate for Deck: the update service and the
diagnostics service.

"**Website**" means the public pages at <https://deckclip.app> and the forms and the plugin catalog
offered there.

## 2. Summary

- Deck keeps your clipboard history on your Mac. Deck does not upload it to us.
- Deck contacts our update service automatically. The checks carry no identifier of your installation
  and no clipboard content.
- Diagnostics are off unless you turn them on.
- Some features send content from your Mac to services and devices that we do not operate: link
  previews, which are on by default, and AI features, sharing and, in versions of Deck that offer it,
  sync, which you set up. Section 4 lists them. We do not receive that content.
- The Website counts visits without storing anything in your browser.
- Feedback that you send through the Website is published.
- We do not show advertising, and we do not sell personal information.

## 3. What Deck stores on your Mac

3.1 Deck stores your clipboard history and the files that belong to it in its storage folder, which is
`~/Library/Application Support/Deck` unless you choose another. It keeps your AI conversations and its
logs under `~/Library/Application Support/Deck`, your settings in the macOS preferences system, secrets
in the macOS Keychain, the plugins that you install in `~/.deck/scripts`, and downloaded updates in
`~/Library/Caches/Deck`. We receive none of this, except what you send us as Sections 5 and 6 describe.

3.2 Deck does not encrypt your history unless you turn on Biometric Protection. With Biometric
Protection on, Deck encrypts the content of history items and saved template payloads with a key kept in
the macOS Keychain, and clears automatic backups and organization snapshots from the previous mode. Some
details of each item stay unencrypted, including its type, its time, its size, an identifier derived
from its content, and the location of the app that it came from. Deck encrypts the memories and notes
of its AI features separately. Deck does not encrypt files received from other devices, AI
conversations, logs or exports that you make.

3.3 Deck keeps the API keys of your AI accounts and your ChatGPT sign-in tokens in the macOS Keychain,
and keeps the last four characters of each API key in its settings so that it can show which key is in
use. If macOS Keychain storage is unavailable for ChatGPT sign-in tokens, Deck falls back to an
owner-only file in its data folder. DeckClip uses a token file of its own with owner-only permissions.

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
the Deck version and protocol version, and sends the items that you share to the devices that you
choose. Starting in Deck 1.4.8, LAN sharing uses an authenticated, end-to-end encrypted protocol (v3)
that is incompatible with 1.4.7 and earlier: discovered devices pin Ed25519 identity keys and encrypt
items, search text and file archives inside an application-layer AES-GCM envelope over macOS's
encrypted transport, and direct address connections perform mutual pre-shared-key authentication and
encrypt all payloads with per-session directional AES-GCM keys.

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

## 5. What we receive through Deck

5.1 **Update service (always on).** Deck checks for updates when it starts, at set times of the day
and when you ask, and downloads an update when you choose to install it. These requests go to our
update service, which runs on Cloudflare and passes them on to GitHub. A check contains no identifier
of your installation, no version number and no clipboard content. A download names the release that is
requested. To limit abuse, the service counts downloads of the installer and visits to release pages
by IP address, and stores the IP address with the date and the count until the day ends. It does not
count update checks. Cloudflare processes your IP address to deliver each response and keeps technical
logs of requests.

5.2 **Diagnostics (off by default).** If you turn on Share Analytics Data, Deck uploads a report to
our diagnostics service once a day. The report contains:

(a) a random identifier that Deck created for your installation (not the name of your Mac);

(b) the versions of Deck and macOS, your language and your time zone;

(c) Deck's memory use during the last 24 hours; and

(d) up to 200 warning, error and crash lines from each of up to two of Deck's log files whose line
timestamps fall strictly within the last 24 hours (older log files are not uploaded). Before upload,
Deck redacts macOS user home paths (`/Users/<name>/` to `~/`) and bearer tokens, and does not log raw
shell output when installing DeckClip. Retained warning and error lines can still contain technical
details such as host names or error messages; they are not designed to contain the content of clipboard
items.

We use the reports to find and fix defects. They are stored on Cloudflare, which deletes each report
about 7 days after it was uploaded. Our service does not add your IP address to a report; Cloudflare
processes it to handle the request. You can stop the uploads at any time by turning the setting off.

## 6. What we receive through the Website and otherwise

6.1 **Analytics.** The Website records page views, arrivals on the Website, and clicks on download and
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

6.2 **Hosting.** Vercel, which hosts the Website, receives your IP address and browser details with
each request, as any web host does, and keeps technical logs under its own policy.

6.3 **Survey.** If you answer a survey, we store your answers, your name and e-mail address if you
give them, your browser's user-agent string and your country. Survey answers are not published.

6.4 **Feedback form.** **If your submission succeeds, the feedback form on the Website creates a
public issue in our repository on GitHub. The issue shows your feedback and, as far as the form
contains them, your name, the name of your Mac, its model, the versions of macOS and Deck, your
language and time zone, the date, and your e-mail address unless you choose to keep it private. That
choice covers only the e-mail field: contact details that you type into the feedback text appear in
the public issue.** When you open the form from Deck, Deck fills in the device details through the
address of the page, and the form shows them folded; you can open and change them before you submit.
If you keep your e-mail address private, we store it in encrypted form, with a one-way hash of it, your
name and a link to the issue, so that we can reply to you.

6.5 **Protection against abuse.** The survey and feedback forms use Cloudflare Turnstile. It runs in
your browser, and our server sends its result and your IP address to Cloudflare for verification.

6.6 **Plugin pages and other requests to third parties.** On the plugin pages your browser requests
download counts and plugin files directly from GitHub, which sees your IP address. The page for
submitting a plugin may keep your draft in the session storage of that browser tab, and clears it when
it prepares your submission. Opening the link that it prepares sends the proposal to GitHub; if the
proposal is too long for a link, the link carries only its title, and you paste the proposal into
GitHub's form yourself. Posting the issue there makes it public under your GitHub account. The page at
`/site-integrations/backlinklog` loads an image from backlinklog.com. Apart from this and Cloudflare
Turnstile, the Website loads nothing from other parties.

6.7 **E-mail.** If you write to us, we receive your e-mail address and whatever you send. When you
choose e-mail feedback in Deck, Deck prepares a message that contains the name of your Mac, its model,
the versions of macOS and Deck, your language and your time zone, which you can edit before you send
it.

6.8 **GitHub.** Issues, pull requests, comments and contributor agreement signatures in our
repositories are public and are handled by GitHub under its privacy statement.

6.9 **Payments.** If you support the development of Deck, the payment service that you use handles
your payment. Depending on the service, we may see your display name, the amount and a message that
you include.

## 7. Why we process personal information, and on what basis

| Processing | Purpose | Basis |
|---|---|---|
| Update service | Deliver updates; limit abuse | Necessary to provide the service that you request; our legitimate interest in keeping it available |
| Diagnostics | Find and fix defects | Your consent, given by turning the setting on |
| Website analytics | Understand how the Website is found and used | Our legitimate interest in measuring use of the Website with the limited information in Section 6.1 |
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

## 8. Who else processes it

8.1 We use these providers to run the Deck Services and the Website. They process personal information
on our behalf, and for some services also for their own purposes under their own privacy policies:

| Provider | Role | Privacy policy |
|---|---|---|
| Cloudflare, Inc. | Runs the update, diagnostics, analytics, survey and feedback services and stores their data; Turnstile; routes our e-mail | <https://www.cloudflare.com/privacypolicy/> |
| Vercel Inc. | Hosts the Website | <https://vercel.com/legal/privacy-policy> |
| GitHub, Inc. | Hosts releases, the repositories and public issues, under its own privacy statement | <https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement> |
| E-mail service providers | Carry and store e-mail | Their own policies |

8.2 We do not sell personal information, and we do not share it for advertising. We disclose it only
to these providers, where you ask us to or have made it public yourself, and where the law requires it.

## 9. Where it is processed

9.1 We are based in mainland China. The providers in Section 8 process and store information in the
United States and in the other countries where they operate. The information described in Sections 5
and 6 goes from your device directly to their servers, so, depending on where you and those servers
are, it is processed outside the country where you live, in places whose data-protection laws may
differ from yours.

9.2 If you are in mainland China, turning on diagnostics, answering a survey or sending feedback sends
the information described in Sections 5.2, 6.3 and 6.4 to the providers named in Section 8, outside
mainland China, for the purposes in Section 7. These features are optional. Use them only if you agree
to that. You can exercise your rights through us, or directly with those providers as their privacy
policies describe.

## 10. How long we keep it

| Information | Kept for |
|---|---|
| Download counts by IP address (update service) | Until the day ends, at most one day |
| Diagnostic reports | About 7 days |
| Website analytics events | 13 months. Section 6.1 describes the daily keys |
| Survey answers | 24 months |
| Private contact details for feedback | 24 months |
| E-mail | Until your request is dealt with and any period for which the law requires us to keep it has ended |
| Technical logs kept by our providers | As long as the provider and our account settings provide |

After an entry is deleted, recovery copies that Cloudflare keeps of the storage concerned can hold it
for Cloudflare's recovery period. A public issue on GitHub stays public until it is deleted there, and
copies that others have made may remain.

## 11. Your rights

11.1 Depending on the law that applies to you, you have the right to know what personal information we
hold about you, to obtain a copy, to have it corrected or deleted, to restrict or object to its
processing, to withdraw consent, to receive it in a portable form, and to have this policy explained to
you.

11.2 To exercise a right, write to <privacy@deckclip.app> and say which service and roughly which dates
are concerned. Diagnostic reports are filed under the identifier of your installation, not under your
name. To find yours, send us that identifier, which the command
`defaults read com.yuzeguitar.Deck diagnosticsClientId` shows in Terminal. We ask only for what we need
to confirm that the request is yours. We answer within the time that the law allows, and in any case
within 30 days.

11.3 You also have the right to complain to the data-protection authority of the place where you live
or work, and to go to court.

## 12. Children

Deck and the Website are not directed to children under 14, or under the age at which the law of your
country lets a child consent to the processing of personal information, if that is higher. We do not
knowingly collect personal information from them. If you believe that a child has sent us personal
information, write to us and we will delete what we hold.

## 13. Security

We protect the personal information that we hold by limiting access to it and by the security measures
of our providers. Requests to the Deck Services and the Website are encrypted in transit. No system is
completely secure.

## 14. Browser signals

The Website does not change what it records in response to a "Do Not Track" signal. We do not sell
personal information and do not share it for cross-context behavioral advertising.

## 15. Changes to this policy

We may change this policy by publishing a new version on the Website and in the repository, with a new
version number and effective date. If a change is significant, we will draw attention to it there before
it takes effect. Where the law requires your consent to a change, we will ask for it.

## 16. Language

This policy is written in English. If a translation differs from the English text, the English text
applies to the extent permitted by applicable law.

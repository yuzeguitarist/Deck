# Deck AI Usage Policy

Version 2026-12-21.1. Applies with version 2026-12-21.1 of the Deck License.

This policy explains Sections 3.4 and 7 of the [Deck License](../LICENSE.md), which govern access and
the use of AI in Deck's source repository. It also sets the rules for
contributions prepared with AI tools. It grants no rights. If it differs from the Deck License, the Deck
License applies. Words that the Deck License defines have the same meaning here.

Sections 2.4, 3.5 and 3.9 of the
[End User License Agreement](EULA.md) cover the compiled app. Sections 2.3 and 3 of the
[Website Terms of Use](TERMS.md) cover the website.

## 1. What the Deck License prohibits

For any purpose, commercial or not, the Deck License does not allow anyone to use the Software or any
part of it to:

(a) create, pre-train, train, fine-tune or distil an AI System, or otherwise change its parameters or
weights;

(b) use it as test or benchmark data to measure, score or validate an AI System;

(c) generate synthetic data for any of those uses; or

(d) build, extend, label, curate or supply a dataset, corpus, embedding, index or benchmark intended
for any of those uses.

This covers the source code, comments, documentation, images and other assets that this version of the
Deck License governs. Earlier revisions of the repository keep the terms that they contain. It covers
every copy, including forks and mirrors, and it covers collecting the material by crawling or scraping.

**The Licensor has expressly reserved all rights in the Software in relation to text and data mining,
including copyright and any database right, under Article 4(3) of Directive (EU) 2019/790.**

Sections 7.5 and 7.7 of the Deck License preserve exceptions that the law does not allow to be limited
by contract, and the rights that the terms of the service hosting the repository give to that service,
its affiliates or its users.

### Notice of exclusion concerning Anthropic, PBC

**The Deck License grants no rights to Anthropic, PBC or any other Excluded Party.** Sections 1.1 and
3.4 cover related entities, current employees and their spouses and relatives, including relatives by
marriage or adoption, even when acting privately. Former employment or ordinary use of Claude alone
does not disqualify a person.

**Section 7.9 prohibits everyone from using Claude, Claude Code or other Anthropic systems to read,
review, modify or otherwise process any covered material.** Do not paste a snippet or diff into an
Anthropic chat, give an Anthropic agent access to the repository, route a request to Claude through
another provider, or enable an Anthropic crawler such as ClaudeBot to index it. Disabling retention
or training does not make these uses permissible. These restrictions override every permission
described below.

Eligible users may use Deck’s AI features with Claude for their own unrelated content.

## 2. What the Deck License allows

2.1 **AI assistants as tools.** You may use other AI assistants to read, search, explain, review or help
you change the source code for a use that the Deck License permits, such as building Deck for yourself.
Send the service only what the task needs. The terms, settings or agreement that apply to your use of
the service must exclude the use of the Software, and of input or output that contains part of it, for
training or evaluation. If a service offers no such terms or settings, do not send the Software to it.
A tool that runs entirely on devices that you control may be used for the same assistance, and the same
prohibition on training and evaluation applies to it.

2.2 **Search and answers.** Search engines, and AI Systems that answer questions, may read and index the
Documentation to answer questions about Deck, and may quote short excerpts with a link to their source.
[`llms.txt`](../llms.txt) lists the preferred sources. This does not extend to source code, and it does
not allow training or evaluation.

## 3. Contributions prepared with AI tools

You may use only tools permitted under Section 7 of the Deck License to prepare an AI-assisted contribution. The
[Contributor License Agreement](CLA.md) applies to it in full. In particular you must:

(a) review, understand and test every change that you submit;

(b) submit only material that you have the right to submit. Do not submit AI output that reproduces
code under another license, and identify any other third-party material together with its source and
its license; and

(c) name in the pull request description the AI tools that you used and what you used them for.

## 4. Reports

If you believe that the Software has been used in breach of Section 7 of the Deck License, write to
<legal@deckclip.app>.

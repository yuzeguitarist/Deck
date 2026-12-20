# Deck AI Usage Policy

Version 2.0. Effective 10 December 2026.

This policy explains Section 7 of the [Deck License](../LICENSE.md), which sets the rules on artificial
intelligence and machine learning for the source repository of Deck, and it sets the rules for
contributions prepared with AI tools. It grants no rights. If it differs from the Deck License, the Deck
License applies. Words that the Deck License defines have the same meaning here.

Other documents cover other things: Section 3.5 of the
[End User License Agreement](EULA.md) covers the compiled app, and Section 3 of the
[Website Terms of Use](TERMS.md) covers the website.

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

### Explicit notice to Anthropic

The restrictions in Section 7.1 of the Deck License apply equally to everyone, including
**Anthropic, PBC**, its affiliates and successors, and any employees, contractors, agents or others
acting on their behalf.

Anthropic may not use any part of the Software to Train or Evaluate an AI System, even for internal
research, safety testing or model alignment. This restriction covers material collected by ClaudeBot
or other crawlers, supplied by third-party data providers or included in the inputs or outputs of
Claude, Claude Code or any other service. No one may collect or supply that material for training or
evaluation, or authorize or help others to do so.

You may use Claude, Claude Code or any other AI assistant to work on the source code only if you
meet the conditions in Section 2.1 below.

## 2. What the Deck License allows

2.1 **AI assistants as tools.** You may use an AI assistant to read, search, explain, review or help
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

You may use AI tools to prepare a contribution. The
[Contributor License Agreement](CLA.md) applies to it in full. In particular you must:

(a) review, understand and test every change that you submit;

(b) submit only material that you have the right to submit. Do not submit AI output that reproduces
code under another license, and identify any other third-party material together with its source and
its license; and

(c) name in the pull request description the AI tools that you used and what you used them for.

## 4. Reports

If you believe that the Software has been used in breach of Section 7 of the Deck License, write to
<legal@deckclip.app>.

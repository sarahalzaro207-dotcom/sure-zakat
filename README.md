# Sure + Zakat: individual follow-up round

This is my individual follow-up to the Foothill hackathon, where our team of four placed second with a Zakat feature for [Sure](https://github.com/we-promise/sure), the open-source personal finance app.

The first commit is our team's code exactly as we submitted it. Everything after it is my work for this round. The brief said to improve what exists instead of adding features, so I added none. What follows covers the four things it asked for: architecture, gaps, product focus, and design over features.

## 1. Architecture: the system, and where Zakat fits

I started from the [GitDiagram of we-promise/sure](https://gitdiagram.com/we-promise/sure). It draws the repo as four layers (20 components, 26 connections):

- **Client surfaces:** the browser UI, a Flutter mobile app and a Tauri desktop app.
- **Rails application:** routes and controllers, identity and authorization, the Family tenant, the ledger (entries, balances, holdings), finance products like the balance sheet and income statement, a versioned JSON API, and the AI assistant.
- **Ingestion and automation:** provider adapters, sync jobs, file import and rules.
- **Data and operations:** PostgreSQL, Redis, Sidekiq workers and the Helm deployment.

Here is that diagram redrawn with our feature added (it only reads from the ledger; the two external calls are the Qaf book search and today's metal prices):

```mermaid
flowchart TB
  subgraph Clients["Client surfaces"]
    Web["Browser UI<br/>Hotwire, Turbo, Stimulus"]
    Mobile["Flutter mobile"]
    Desktop["Tauri desktop"]
  end

  subgraph Rails["Rails application"]
    Routes["Routes & controllers"]
    Auth["Identity & authorization"]
    API["Versioned JSON API"]
    Family["Family tenant"]
    Ledger["Ledger & portfolio<br/>accounts, entries, holdings"]
    Balances["Balance & holding derivation"]
    Products["Finance products<br/>balance sheet, income statement"]
    Assistant["Assistant & vector tools"]
    Zakat["Zakat assessment<br/>(our feature, read-only)"]
  end

  subgraph Ingest["Ingestion & automation"]
    Providers["Provider adapters"]
    Normalize["Provider normalization"]
    Sync["Sync orchestration"]
    Import["File import pipeline"]
    Rules["Normalization & rules"]
  end

  subgraph Ops["Data & operations"]
    PG[("PostgreSQL")]
    Sidekiq["Sidekiq workers"]
    Redis[("Redis")]
    Helm["Helm deployment"]
  end

  Qaf["Qaf book search<br/>(external)"]
  Prices["gold-api.com<br/>metal prices (external)"]

  Web -->|HTML requests| Routes
  Mobile -->|JSON API| API
  Desktop -->|HTML requests| Routes
  Routes --> Auth
  API --> Auth
  Auth -->|scope tenant| Family
  Family -->|owns financial records| Ledger
  Ledger --> Balances
  Balances -->|portfolio state| Products
  Products -->|exposes projections| API
  Assistant --> Products
  Zakat -->|reads, never writes| Ledger
  Routes --> Zakat
  Zakat -->|search only| Qaf
  Zakat -->|today's price| Prices

  Providers -->|remote payloads| Normalize
  Normalize -->|imported transactions| Ledger
  Import --> Rules
  Rules -->|enriched records| Ledger
  Sync -->|fetch provider data| Providers
  Sync -->|enqueue work| Sidekiq
  Sidekiq --> Redis
  Ledger -->|persist| PG
  Helm -->|web and worker workload| Rails
```

Then I checked that map against the code by following a request from `config/routes.rb` through the controller to `Current.user`, to `user.finance_accounts`, and down to each account's balance and holdings. Two things the diagram doesn't show shaped everything else:

- Every query is scoped to the family and to what the user may see. Accounts can be shared, so being in a family doesn't mean seeing every account.
- Amounts are never converted behind your back. Each one carries its own currency.

**Where Zakat sits.** It's another read-only view over the ledger, in the same layer as the balance sheet and income statement. It reads accounts through the same access scope as the rest of the app and never writes to balances or transactions. Its only tables are the user's own answers about their assets and saved snapshots. It sits behind Sure's preview-features switch, and its outside calls are the Qaf book search and, for cash, today's gold and silver prices.

```
Zakat page ──► Zakat::Assessor
                 ├─ LineBuilder   the user's own accounts; investment accounts are split into holdings + cash so nothing is counted twice
                 ├─ Classifier    what is each asset (savings gold, personal jewellery, a car for personal use, ...)
                 ├─ Calculator    Hanbali rules: nisab, hawl in Hijri years, 2.5%
                 └─ Policy        one versioned object that holds every religious choice
               ──► one snapshot ──► the page, or saved as an assessment only its creator can see
```

The design choice I kept is that the app never shows a silent zero. When it doesn't know something (a missing weight, a rule nobody has decided), the item gets a status and a reason instead of a number. For Zakat, a wrong "nothing is due" is worse than "we can't tell yet".

## 2. Gaps I found and fixed

I found these by reading the code, running the app on the demo data, and running the tests.

**Gold and silver entered in grams gave no result.** The details form asks for weight in grams, which is how most people know their gold. But the policy never defined how many grams make a mithqal or a dirham, so every gram entry came back as "deferred". The feature could almost never show an amount. I adopted the conversion most contemporary fatwas use: 20 mithqal = 85 g of gold and 200 dirham = 595 g of silver ([IslamWeb fatwa 2055](https://www.islamweb.net/ar/fatwa/2055/)). That is 4.25 g per mithqal and 2.975 g per dirham. Scholars differ slightly on the exact weight of a mithqal, but the value lives in one place (`app/models/zakat/policy.rb`), so it's a one-line change. I bumped the policy version to `2026.12-v2`, so each saved assessment records which rules it ran under. The tests check the exact boundary for both metals: 85 g of gold is exactly nisab, 84.99 g is below it.

**Cash and bank balances were never calculated.** The page said "deferred" for every checking and savings account, which for most users is most of what they own. I adopted one rule: cash is measured against the **lower of the gold nisab and the silver nisab, priced on the day of the assessment**, which is the position that favours the recipients (the policy already cites that source as S7). The app gets today's gold and silver prices from the free gold-api.com endpoint, works out both nisabs in the family's currency, and takes the smaller one. Today that is the silver nisab, 595 g. The hawl is read from the balances Sure already records: it starts the last time total cash reached the nisab and restarts after any drop below it. If the whole year isn't covered by recorded balances, or more than one year has passed, the result is deferred, not guessed. Zakat is 2.5% of the cash balance. Balances in another currency are converted at today's exchange rate; if a rate can't be found, the cash is deferred instead of being left out.

What this does *not* do, on purpose: it only prices *today*, because the price source keeps no history, so a past assessment date is deferred and the history is measured against today's nisab; checking and savings accounts only (cash inside an investment account, CDs and money-market accounts are still deferred); and any recorded debt still blocks the result, because deducting a debt needs its own rule. If the price service is down, cash says so instead of showing a number.

**The app container couldn't start.** The upload had dropped the executable permission on all 17 scripts in `bin/`, including `bin/docker-entrypoint`, which the Dockerfile uses to start the app. I restored it.

**The README was a binary file.** It ended with a line saved in a different text encoding, so GitHub refused to show it as text. I rebuilt it from Sure's original.

I ran the Zakat tests (models, controllers, helper and the Qaf client) and they pass. I did not run the rest of Sure's test suite.

## 3. Product focus

The people this is for use Sure to keep track of their money and want to know their Zakat without a spreadsheet and without guessing. The value is an answer they can trust, with the reasoning visible, and that's why the "never a false zero" rule matters most.

Two changes a user would notice: someone who knows their gold in grams now gets an answer instead of "can't tell", and someone whose wealth is mostly in the bank now gets one too. Together they cover most of what people actually own. The summary at the top of the page shows the cash amount next to any gold and silver in weight, and each line explains why it is due, not due yet, or deferred. I didn't redesign any screen in this round.

## 4. Design over features

I know cash is the closest thing here to a new feature. I counted it as a gap fix because the feature promises to tell you your Zakat, and without cash it couldn't for most people. I built it on the structures that were already there (the policy object, the hawl dates, the debt gate, the status and reason system) and added no new screens.

Three things I chose not to build:

- **Debts.** Any recorded debt still stops the cash and gold results. Debt is in money and gold is in weight, so deducting one from the other needs a rule on how to allocate it. I'd rather show "blocked, and here is why" than guess.
- **A price history.** The price source only knows today. Keeping our own daily price table would let past assessment dates work, but that is more to build and maintain, and it wasn't needed for the main case.
- **Investments, CDs, money-market accounts and trade goods.** Each needs its own valuation rule.

**What I'd do next:** settle the debt rule with a scholar; show the price and the nisab used on the page (today they are in the saved calculation, not on screen); then watch real users go through the page and fix the wording where they get stuck.

## Running it

```bash
cp compose.example.yml compose.yml   # change `image:` to `build: .` for web and worker
docker compose up -d --build
```

Open http://localhost:3000, turn on preview features in Settings → Preferences, and open **Zakat** in the sidebar.

Zakat tests:

```bash
bin/rails test test/models/zakat test/controllers/zakat test/controllers/zakat_controller_test.rb test/helpers/zakat_helper_test.rb test/models/provider/qaf_test.rb
```

---

[![Ask DeepWiki](https://img.shields.io/badge/Ask-DeepWiki-blue)](https://deepwiki.com/we-promise/sure)
[![View performance data on Skylight](https://badges.skylight.io/typical/s6PEZSKwcklL.svg)](https://oss.skylight.io/app/applications/s6PEZSKwcklL)
[![Dosu](https://raw.githubusercontent.com/dosu-ai/assets/main/dosu-badge.svg)](https://app.dosu.dev/a72bdcfd-15f5-4edc-bd85-ea0daa6c3adc/ask)
[![Pipelock Security Scan](https://github.com/we-promise/sure/actions/workflows/pipelock.yml/badge.svg)](https://github.com/we-promise/sure/actions/workflows/pipelock.yml)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/we-promise/sure/main/docs/screenshots/dashboard-dark.webp">
  <img alt="The Sure dashboard in two columns (cashflow, net worth, spending and outflows) beside the AI assistant answering a question about savings" src="https://raw.githubusercontent.com/we-promise/sure/main/docs/screenshots/dashboard-light.webp">
</picture>

<p align="center">
  <!-- Keep these links. Translations will automatically update with the README. -->
  <a href="https://readme-i18n.com/de/we-promise/sure">Deutsch</a> | 
  <a href="https://readme-i18n.com/es/we-promise/sure">Español</a> | 
  <a href="https://readme-i18n.com/fr/we-promise/sure">Français</a> | 
  <a href="https://readme-i18n.com/ja/we-promise/sure">日本語</a> | 
  <a href="https://readme-i18n.com/ko/we-promise/sure">한국어</a> | 
  <a href="https://readme-i18n.com/pt/we-promise/sure">Português</a> | 
  <a href="https://readme-i18n.com/ru/we-promise/sure">Русский</a> | 
  <a href="https://readme-i18n.com/zh/we-promise/sure">中文</a>
</p>

# Sure: The personal finance app for everyone

<b>Get
involved: [Discord](https://discord.gg/36ZGBsxYEK) • [Website](https://sure.am) • [Issues](https://github.com/we-promise/sure/issues)</b>

> [!IMPORTANT]
> This repository is a community fork of the now-abandoned Maybe Finance project. <br />
> Learn more in their [final release](https://github.com/maybe-finance/maybe/releases/tag/v0.6.0) doc.

## Backstory

The [Maybe Finance](https://github.com/maybe-finance/maybe) (archived/abandoned repo) team spent most of 2021–2022 building a full-featured personal finance and wealth management app. It even included an “Ask an Advisor” feature that connected users with a real CFP/CFA — all included with your subscription.

The business end of things didn't work out, and so they stopped developing the app in mid-2023.

After spending nearly $1 million on development (employees, contractors, data providers, infra, etc.), the team open-sourced the app. Their goal was to let users self-host it for free — and eventually launch a hosted version for a small fee.

They actually did launch that hosted version … briefly.

That also didn’t work out — at least not as a sustainable B2C business — so now here we are: hosting a community-maintained fork to keep the codebase alive and see where this can go next.

Join us!

## Hosting Sure

Sure is a fully working personal finance app that can be [self hosted with Docker](docs/hosting/docker.md).
Sure can be accessed from a browser, the macOS desktop app, the mobile app, API
clients, and LLM agents. See [Sure Clients](docs/clients.md) for an overview.

## Forking and Attribution

This repo is a community fork of the archived Maybe Finance repo.
You’re free to fork it under the AGPLv3 license — but we’d love it if you stuck around and contributed here instead.

To stay compliant and avoid trademark issues:

- Be sure to include the original [AGPLv3 license](https://github.com/maybe-finance/maybe/blob/main/LICENSE) and clearly state in your README that your fork is based on Maybe Finance but is **not affiliated with or endorsed by** Maybe Finance Inc.
- "Maybe" is a trademark of Maybe Finance Inc. and therefore, use of it is NOT allowed in forked repositories (or the logo)

## Performance Issues

With data-heavy apps, inevitably, there are performance issues. We've set up a public dashboard showing the problematic requests seen on the demo site, along with the stacktraces to help debug them.

[https://www.skylight.io/app/applications/s6PEZSKwcklL/recent/6h/endpoints](https://oss.skylight.io/app/applications/s6PEZSKwcklL/recent/6h/endpoints)

Any contributions that help improve performance are very much welcome.

## Local Development Setup

**If you are trying to _self-host_ the app, [read this guide to get started](docs/hosting/docker.md).**

The instructions below are for developers to get started with contributing to the app.

### Requirements

- See `.ruby-version` file for required Ruby version
- PostgreSQL >9.3 (latest stable version recommended)
- Redis > 5.4 (latest stable version recommended)

### Getting Started
```sh
cd sure
cp .env.local.example .env.local
bin/setup
bin/dev

# Optionally, load demo data
rake demo_data:default
```

Visit http://localhost:3000 to view the app.

If you loaded the optional demo data, log in with these credentials:

- Email: `user@example.com`
- Password: `Password1!`

For further instructions, see guides below.

### Setup Guides

- [Mac dev setup](https://github.com/we-promise/sure/wiki/Mac-Dev-Setup-Guide)
- [Linux dev setup](https://github.com/we-promise/sure/wiki/Linux-Dev-Setup-Guide)
- [Windows dev setup](https://github.com/we-promise/sure/wiki/Windows-Dev-Setup-Guide)
- Dev containers - visit [this guide](https://code.visualstudio.com/docs/devcontainers/containers)

### One-click Install

Render expects each button target branch to have a `render.yaml` at the repository root. The branch-ready Blueprint files live in `branches/<branch-name>/render.yaml` in a separate repo and can be copied to each corresponding branch root.

| Option | What it deploys | `latest` | `stable` |
| --- | --- | --- | --- |
| **Sure - No AI** | Sure web, Sidekiq worker, Render Postgres, and Render Key Value. AI tokens are intentionally blank. | [![Deploy to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/we-promise/sure-render-templates/tree/sure-no-ai-latest) | [![Deploy to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/we-promise/sure-render-templates/tree/sure-no-ai) |
| **Sure - Simple AI** | Sure with OpenAI-backed AI settings, pgvector-ready Postgres, Sidekiq, and Render Key Value. Render prompts for the OpenAI token. | [![Deploy to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/we-promise/sure-render-templates/tree/sure-simple-ai-latest) | [![Deploy to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/we-promise/sure-render-templates/tree/sure-simple-ai) |
| **Sure - External AI** | Sure with external assistant settings plus AlphaClaw, which manages the OpenClaw gateway on Render. | [![Deploy to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/we-promise/sure-render-templates/tree/sure-external-ai-latest) | [![Deploy to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/we-promise/sure-render-templates/tree/sure-external-ai) |

[![Run on PikaPods](https://www.pikapods.com/static/run-button.svg)](https://www.pikapods.com/pods?run=sure)

[![Deploy on Hostim](https://hostim.dev/img/deploy-button.svg)](https://console.hostim.dev/dashboard?preview=1&modal=1&template=sure)

## License and Trademarks

Maybe and Sure are both distributed under
an [AGPLv3 license](https://github.com/we-promise/sure/blob/main/LICENSE).
- "Maybe" is a trademark of Maybe Finance, Inc.
- "Sure" is not, and refers to this community fork.

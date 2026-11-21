# Mentoma Skills Guide

Codex skills live in `.agents/skills/`; the original Claude copies remain in `.claude/skills/` for compatibility. In Cursor there is usually no shell binary — you **invoke them in chat**. A few support slash forms.

## How to run any skill

```text
use <skill-name>
use <skill-name>: <your task>
/<skill-name>          # only where noted below
```

Skills marked **you must invoke** will not auto-load — say the name explicitly.

---

## Quick mental model

1. **Ship Mentoma features** → `nest-feature` / `react-feature` / `prisma-migration` / `feature-toggle` / `structured-logging`
2. **Decide / scope** → `founder-coach` (product) · `hormozi` / `naval` / `rubin` (mindset)
3. **Big multi-file job** → `/orchestrate`
4. **UI look** → `impeccable` first; then a taste skill if you want a direction
5. **Motion** → `find-animation-opportunities` → `animate` → `review-animations`
6. **Security** → `security-specialist` (static) then `security-pentest` (attack)

---

## Mentoma / product (use often)

| Skill | When to use | Command |
|---|---|---|
| `founder-coach` | Ship vs polish, pricing/architecture tradeoffs, “is this ready?” | `use founder-coach: …` |
| `orchestrate` | Big task → Opus plans, Sonnet/Haiku build chunks | `/orchestrate …` or `use orchestrate: …` |
| `nest-feature` | New Backend domain module (controller/service/DTOs) | `use nest-feature: add X` |
| `react-feature` | New AdminPanel/edusphere page, hook, API client | `use react-feature: add X` |
| `prisma-migration` | Schema change / migration (shadow DB workaround) | `use prisma-migration: …` |
| `feature-toggle` | Lesson access, enrollment, plan limits | `use feature-toggle: …` |
| `structured-logging` | Add/audit Loki logs (event/action catalog) | `use structured-logging: …` |
| `commit-summary` | Per-repo commit messages after edits | `use commit-summary` |
| `security-pentest` | White-hat exploit hunt (tenant/auth/payments) | `use security-pentest` |
| `security-specialist` | Static SAST / deps / secrets audit | `use security-specialist` |
| `seo-expert` | Public edusphere SEO (titles, sitemap, JSON-LD) | `use seo-expert: …` |
| `marketing-specialist` | Landing/pricing copy, launch, acquisition | `use marketing-specialist: …` |
| `ui-pixel-perfect` | Match design, spacing, RTL, polish UI | `use ui-pixel-perfect: …` |

---

## Advisors

| Skill | When to use | Command |
|---|---|---|
| `hormozi` | Offers, pricing, leads, sales, scaling | `use hormozi: …` |
| `naval` | Leverage, judgment, wealth, life decisions | `use naval: …` |
| `rubin` | Taste, creative truth, editing instinct | `use rubin: …` |

---

## Design system (pick one direction, don’t stack)

| Skill | When to use | Command |
|---|---|---|
| `impeccable` | Main design workflow: shape/audit/polish/animate… | `/impeccable audit …` · `/impeccable polish …` · `use impeccable: …` |
| `design-taste-frontend` | Anti-generic landing/redesign (default taste) | `use design-taste-frontend: …` |
| `design-taste-frontend-v1` | Only if you need old v1 behavior | `use design-taste-frontend-v1` |
| `high-end-visual-design` | Agency-level fonts/spacing/shadows | `use high-end-visual-design` |
| `minimalist-ui` | Clean editorial / monochrome | `use minimalist-ui` |
| `industrial-brutalist-ui` | Raw, terminal/Swiss data UI | `use industrial-brutalist-ui` |
| `redesign-existing-projects` | Upgrade an existing site without rewrite | `use redesign-existing-projects` |
| `stitch-design-taste` | Generate Stitch `DESIGN.md` | `use stitch-design-taste` |
| `brandkit` | Brand boards / identity image decks | `use brandkit` |
| `image-to-code` | Generate design images then implement exactly | `use image-to-code` |
| `imagegen-frontend-web` | Section-by-section web mock images | `use imagegen-frontend-web` |
| `imagegen-frontend-mobile` | Mobile screen concept images | `use imagegen-frontend-mobile` |
| `gpt-taste` | GSAP / AIDA / randomized layout experiments | `use gpt-taste` |
| `emil-design-eng` | Emil Kowalski polish philosophy | `use emil-design-eng` |
| `apple-design` | Spring / gesture / sheet feel on web | `use apple-design` |

`impeccable` also supports verbs such as `audit`, `polish`, `shape`, `animate`, `critique`, `hooks`, `doctor`. Example: `/impeccable polish AdminPanel/components/support`.

---

## Motion / animation

| Skill | When to use | Command |
|---|---|---|
| `animate` | Build a web animation from scratch | `use animate: …` |
| `animate-expo` | React Native / Expo animation | `use animate-expo: …` |
| `animation-vocabulary` | Name a vague motion (“bouncy popover”) | `use animation-vocabulary: …` |
| `find-animation-opportunities` | Audit what *should* animate (read-only) | `use find-animation-opportunities` |
| `improve-animations` | Audit + plans for other agents (read-only) | `use improve-animations` |
| `review-animations` | Craft review of motion code (**you must invoke**) | `use review-animations` |

---

## UI helpers (explicit only)

| Skill | When to use | Command |
|---|---|---|
| `prototype` | Several UI variants + picker (**you must invoke**) | `use prototype: …` |
| `pick-ui-library` | Choose chart/toast/dnd/OTP lib (**you must invoke**) | `use pick-ui-library: …` |
| `ask-sonner` | Sonner toast setup/API | `use ask-sonner` |
| `break-ui` | Stress UI with worst-case data | `use break-ui: …` |
| `mobile-native` | Make web feel native on phone | `use mobile-native` |
| `full-output-enforcement` | Force full unabridged code output | `use full-output-enforcement` |
| `write-swift` | Modern Swift / concurrency (rare in this repo) | `use write-swift` |

---

## Per-app skill copies

Skills are mirrored under each app repo so Codex can load them when that repo is opened directly:

- `Backend/.agents/skills/` — Nest, Prisma, logging, security, feature-toggle, founder-coach, commit-summary
- `AdminPanel/.agents/skills/` — React, UI/UX, SEO, pixel-perfect, logging, react-feature, founder-coach
- `edusphere/.agents/skills/` — same frontend set as AdminPanel

When working from the monorepo root, use `.agents/skills/`; when an app repo is opened directly, use its local `.agents/skills/` copy.

---

## Related paths

| Path | Purpose |
|---|---|
| `.agents/skills/<name>/SKILL.md` | Codex skill instructions |
| `.claude/skills/<name>/SKILL.md` | Claude-compatible copy |
| `docs/skills-guide.md` | This catalog (when / how to invoke) |
| `AGENTS.md` | Project coding + business rules (always on) |

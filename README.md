# Vidmate

Automatic video editor for iPhone and Mac (code name Easea: the Xcode project, Swift modules and folders keep that name).

AI video editor: record or import talking-to-camera videos and get the first cut made for you.

- **iOS and macOS app**: see [`apple/README.md`](apple/README.md).
- **Cut planner**: `POST /api/cut-plan` in this web app (`src/lib/cut-planner/`), used by the iOS/macOS app. Uses OpenAI's GPT-6.3 Astra (`gpt-6.3-astra`, Responses API, strict JSON schema) when the `OPENAI_API_KEY` secret is set in Lovable; otherwise falls back to Claude with `ANTHROPIC_API_KEY`. Set `EDITOR_PROVIDER=anthropic` or `openai` to force one.
- **Web**: the Lovable project below.

This project was built with [Lovable](https://lovable.dev).

## Build with Lovable

Continue developing this project in the [Lovable editor](https://lovable.dev/projects/25316222-db16-4f72-b29a-7e918f9ebef4).

- **Ship faster**: describe what you want to build and Lovable handles the code.
- **Stay in sync**: every change made in Lovable is committed straight to this repository.
- **Full ownership**: this code is yours. Push to `main` on GitHub and your changes sync back into Lovable, ready for your next prompt.

## Development

Prefer working locally? You need Node.js and npm — [install with nvm](https://github.com/nvm-sh/nvm#installing-and-updating).

```sh
git clone <this-repository-url>
cd <repository-name>
npm i
npm run dev
```

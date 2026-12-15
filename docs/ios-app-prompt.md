# Prompt: build a native iOS app (.ipa) in the cloud

Fill in the [brackets] and paste into a Claude Code session that has a GitHub repository attached.

```text
Build me a native iOS app and send me the installable .ipa. I'll install it with Sideloadly.

Brand name: [BRAND NAME]
What the app does: [DESCRIPTION: who it's for, the main things a user does, any must-have features]
Reference designs for the UI/UX: [attach screenshots, Figma/Claude design links, or name apps whose look you want]
Platforms: iPhone (also a Mac app as a .dmg: [yes/no])

How to work. Follow these exactly:
- Don't tell me you can't build an iOS app and don't ask whether I have Xcode or a Mac. I don't need either. Build in the cloud: put the project in this GitHub repository and use GitHub Actions macOS runners to compile, test and package it.
- Set it up the way that works without signing: SwiftUI, iOS 17+, the Xcode project generated with XcodeGen (project.yml), and a workflow that builds an unsigned Release .ipa (Payload/<App>.app zipped) and uploads it as a workflow artifact. If a Mac app is requested, also build an ad-hoc signed .app and package it as a .dmg with hdiutil.
- Don't ask me questions you can answer yourself. Pick sensible defaults, note your assumptions in one short list at the end, and keep going. Ask me only if something truly blocks you, such as a paid API key, and then use the secure credential form, never chat.
- Match my reference designs closely: colours, typography, spacing, corner radii, layout and navigation. Touch targets at least 44 pt, readable text, and it should feel native on iPhone.
- Make it actually work, not a mockup: real data handling, persistence, and the core flows end to end. No placeholder screens or lorem ipsum.
- Keep any secret keys off the device. If the app needs an AI model or another paid API, put it behind a small server endpoint and have the app call that.
- Test before you hand it over: unit tests for the logic, and CI must pass (build + tests). If CI fails, read the logs, fix it and push again until it's green.
- When it's green, download the .ipa (and .dmg) from the workflow artifacts and send me the files directly, plus the GitHub artifact links.
- Commit to a feature branch and open a draft pull request. Don't push to main or merge without asking.

Finish with: what you built, how to install it with Sideloadly, what you assumed, and anything left to do.
```

Tips: the repo must allow GitHub Actions (a public repo avoids billing limits); free Apple IDs make
sideloaded apps expire after 7 days (max 3 apps); to keep AI out of the app's wording, add "The app must
never mention AI or which model it uses."

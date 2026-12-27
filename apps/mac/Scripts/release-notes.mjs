// Writes release notes from commit messages since the previous version tag.
//   node Scripts/release-notes.mjs v0.2.0
import { execFileSync } from "node:child_process";

const tag = process.argv[2];
const git = (...args) => execFileSync("git", args, { encoding: "utf8" }).trim();
const tags = git("tag", "--list", "v*", "--merged", tag, "--sort=-v:refname").split("\n").filter(Boolean);
const previous = tags[tags.indexOf(tag) + 1];
const range = previous ? `${previous}..${tag}` : tag;
const subjects = git("log", "--no-merges", "--reverse", "--format=%s", range, "--", ":/apps/mac").split("\n");

// Other types, such as build and test, don't matter to people using the app.
const sections = { feat: "New", fix: "Fixed", perf: "Faster" };
const groups = { breaking: [], feat: [], fix: [], perf: [] };
for (const subject of subjects) {
  const match = subject.match(/^(\w+)(?:\([^)]*\))?(!)?:\s*(.+)$/);
  if (!match) continue;
  const [, type, breaking, text] = match;
  if (breaking) groups.breaking.push(text);
  else groups[type]?.push(text);
}

const output = [];
for (const [type, title] of Object.entries({ breaking: "Important changes", ...sections })) {
  if (groups[type].length) output.push(`## ${title}\n\n${groups[type].map((text) => `- ${text}`).join("\n")}`);
}
output.push(`## Install

Needs an Apple Silicon Mac with macOS 14.4 or later.

1. Download the \`.dmg\` below, open it, and drag **Couchlight** to **Applications**.
2. Open it once. macOS blocks it, because the app is not notarised by Apple.
3. Go to **System Settings > Privacy & Security**, scroll down, and choose **Open Anyway**.

Or allow it in Terminal:

\`\`\`sh
xattr -dr com.apple.quarantine /Applications/Couchlight.app
\`\`\`

## Licences

Couchlight is MIT. It includes AetherEngine 7.87.0 (LGPL 3.0) and FFmpeg 9.1 (LGPL 2.1), whose [source and build script](https://github.com/superuser404notfound/FFmpegBuild/tree/4.4.0) are public. All licence texts are in the app under **Settings > About**.`);
console.log(output.join("\n\n"));

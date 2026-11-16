// Everything a non-developer may want to change lives here.
const repo = 'https://github.com/Alexanderhnj/typefix';

export const site = {
  name: 'Typefix',
  tagline: 'Typos fix themselves.',
  description:
    'Typefix fixes typos in every app on your Mac the moment you finish a word. A small AI model on your Mac picks the right fix, and nothing you type leaves it. Free and open source.',
  repo,
  // The newest build from GitHub Releases.
  downloadUrl: `${repo}/releases/latest`,
  issuesUrl: `${repo}/issues`,
  contributingUrl: `${repo}/blob/main/CONTRIBUTING.md`,
  license: 'MIT',
  requirements: 'macOS 14 Sonoma or later',
  // The builds are not signed with an Apple Developer ID yet, so macOS asks once before the first launch.
  unsigned: true,
};

/** A file in `public/`, under the base path the site is served from (`/typefix/` on GitHub Pages). */
export const asset = (path: string) => `${import.meta.env.BASE_URL.replace(/\/$/, '')}/${path.replace(/^\//, '')}`;

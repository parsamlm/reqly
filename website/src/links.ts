// Where the site links to. The Mac's download is the latest release's Reqly.zip, which the release
// workflow adds to every Mac release, so the link stays the same from one version to the next.
const repo = 'https://github.com/parsamlm/reqly';

// Windows releases are never the latest release, which the Mac's updates read, so the site names
// the newest. Change it with each Windows release: both Windows links below follow it.
const windowsTag = 'windows-v1.0.0-beta.2';

// Linux releases aren't the latest release either. Change it with each Linux release: the two
// packages' names, their links and the release page's follow it. Its version is the tag's, with
// a - for a beta, as the release names its files (linux/scripts/release-draft.sh).
const linuxTag = 'linux-v1.0.0-beta.1';
const linuxVersion = linuxTag.replace(/^linux-v/, '');
const linuxDebs = {
	amd64: `reqly-${linuxVersion}-amd64.deb`,
	arm64: `reqly-${linuxVersion}-arm64.deb`,
};

export const links = {
	github: repo,
	mac: `${repo}/releases/latest/download/Reqly.zip`,
	// The newest Windows release's installer, and its release page, for its notes.
	windowsSetup: `${repo}/releases/download/${windowsTag}/Reqly.App-win-Setup.exe`,
	windows: `${repo}/releases/tag/${windowsTag}`,
	// The newest Linux release's two packages, their file names for the docs' commands, and its
	// release page. Browsers say x86_64 on every Linux, so the site offers both.
	linuxDebAmd64: `${repo}/releases/download/${linuxTag}/${linuxDebs.amd64}`,
	linuxDebArm64: `${repo}/releases/download/${linuxTag}/${linuxDebs.arm64}`,
	linuxDebFiles: linuxDebs,
	linux: `${repo}/releases/tag/${linuxTag}`,
	// apt.reqly.net, the repository the package adds, and the key it's signed with.
	apt: 'https://apt.reqly.net',
	aptKey: 'https://apt.reqly.net/reqly-archive-keyring.pgp',
	releases: `${repo}/releases`,
	issues: `${repo}/issues`,
	roadmap: `${repo}/blob/main/ROADMAP.md`,
	trademarks: `${repo}/blob/main/TRADEMARKS.md`,
	license: `${repo}/blob/main/LICENSE`,
	homebrew: 'brew install --cask parsamlm/reqly/reqly',
	docs: '/docs/',
	privacy: '/privacy/',
};

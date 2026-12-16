export const VULPI_KNOWN_TOP_LEVEL_DIRS = [
	'.clusterfuzzlite',
	'.github',
	'assets',
	'bin',
	'bundler',
	'capabilities',
	'cmd',
	'docs',
	'examples',
	'fuzz',
	'ipc',
	'platform',
	'plugins',
	'runtime',
	'schemas',
	'skills',
	'tools',
	'updater',
	'webview',
	'window',
];

export const VULPI_DANGER_CONFIG = {
	repoName: 'vulpi-apps/vulpi',
	knownTopLevelDirs: VULPI_KNOWN_TOP_LEVEL_DIRS,
	allowedSubmoduleVmods: ['webview/v.mod', 'plugins/v.mod', 'plugins/adapters/v.mod'],
};

export const DOT_GITHUB_DANGER_CONFIG = {
	repoName: 'vulpi-apps/.github',
	knownTopLevelDirs: ['.github', 'ISSUE_TEMPLATE', 'assets', 'danger', 'profile'],
	allowedSubmoduleVmods: [],
};

export const ORG_DANGER_CONFIGS = {
	'vulpi-apps/vulpi': VULPI_DANGER_CONFIG,
	'vulpi-apps/.github': DOT_GITHUB_DANGER_CONFIG,
	'vulpi-apps/js': {
		repoName: 'vulpi-apps/js',
		knownTopLevelDirs: ['.github', 'packages', 'scripts', 'src', 'test'],
		allowedSubmoduleVmods: [],
	},
	'vulpi-apps/examples': {
		repoName: 'vulpi-apps/examples',
		knownTopLevelDirs: [
			'.github',
			'ai-app-playground',
			'desktop-notes-studio',
			'ipc-echo',
			'markdown-editor',
			'minimal',
			'mobile-probe',
			'mobile-showcase',
			'multimedia-studio',
			'multi-window',
			'notes',
			'plugin-bridge',
			'streaming-workbench',
		],
		allowedSubmoduleVmods: [],
	},
	'vulpi-apps/benchmarks': {
		repoName: 'vulpi-apps/benchmarks',
		knownTopLevelDirs: [
			'.github',
			'apps',
			'binary-ipc-bench',
			'e2e-ipc-bench',
			'ipc-bench',
			'results',
			'scripts',
			'tests',
		],
		allowedSubmoduleVmods: [],
	},
	'vulpi-apps/conformance': {
		repoName: 'vulpi-apps/conformance',
		knownTopLevelDirs: ['.github', 'fixtures', 'tests'],
		allowedSubmoduleVmods: [],
	},
	'vulpi-apps/website': {
		repoName: 'vulpi-apps/website',
		knownTopLevelDirs: ['.github', 'docs', 'es', 'public', 'scripts', 'src'],
		allowedSubmoduleVmods: [],
	},
	'vulpi-apps/vulpi-apps.github.io': {
		repoName: 'vulpi-apps/vulpi-apps.github.io',
		knownTopLevelDirs: ['.github', 'public', 'scripts', 'src'],
		allowedSubmoduleVmods: [],
	},
};

export const DEFAULT_DANGER_CONFIG = VULPI_DANGER_CONFIG;

export function resolveDangerConfig(repoFullName) {
	const key = String(repoFullName ?? '').trim();
	return ORG_DANGER_CONFIGS[key] ?? VULPI_DANGER_CONFIG;
}

const ISSUE_KEYWORDS =
	'(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?|refs?|part\\s+of)';
const ISSUE_TARGET =
	'(?:#\\d+|[\\w.-]+\\/[\\w.-]+#\\d+|https:\\/\\/github\\.com\\/[\\w.-]+\\/[\\w.-]+\\/issues\\/\\d+)';
const ISSUE_REF_RE = new RegExp(
	`(?:^|[^\\w])${ISSUE_KEYWORDS}\\s*:?\\s+${ISSUE_TARGET}(?![\\w/])`,
	'i'
);

export const EXEMPT_BOT_LOGINS = new Set([
	'dependabot[bot]',
	'dependabot-preview[bot]',
	'renovate[bot]',
	'github-actions[bot]',
	'pre-commit-ci[bot]',
]);

export const EXEMPT_MAINTAINER_LOGINS = new Set([
	'medvednikov',
	'ulises-jeremias',
]);

export const PROTECTED_RESERVED_PR_NUMBERS = new Set([6, 8]);

export const PROTECTED_RESERVED_BRANCHES = new Set([
	'feat/linux-system-tray',
	'feat/native-menus-desktop',
]);

export function stripHtmlComments(text) {
	return String(text ?? '').replace(/<!--[\s\S]*?-->/g, '');
}

export function hasLinkedIssue(_title, strippedBody) {
	return ISSUE_REF_RE.test(String(strippedBody ?? ''));
}

export function isExemptBot(pr) {
	const user = pr?.user ?? {};
	const login = String(user.login ?? '').toLowerCase();
	const type = String(user.type ?? '').toLowerCase();
	return type === 'bot' || login.endsWith('[bot]') || EXEMPT_BOT_LOGINS.has(login);
}

export function isExemptMaintainer(pr) {
	const user = pr?.user ?? {};
	const login = String(user.login ?? '').toLowerCase();
	const association = String(pr?.author_association ?? '').toUpperCase();
	return EXEMPT_MAINTAINER_LOGINS.has(login) || association === 'OWNER';
}

export function isProtectedReservedPr(pr) {
	const prNumber = Number(pr?.number);
	const headRef = String(pr?.head?.ref ?? '');
	const baseRepo = String(pr?.base?.repo?.full_name ?? '');
	const isVulpiCore = !baseRepo || baseRepo === 'vulpi-apps/vulpi';
	if (isVulpiCore && PROTECTED_RESERVED_PR_NUMBERS.has(prNumber)) {
		return true;
	}
	return PROTECTED_RESERVED_BRANCHES.has(headRef);
}

// Per vulpi-apps ENGINEERING_STANDARDS.md: never auto-close PRs on opened;
// especially never auto-close org owners/maintainers or protected PRs #6/#8.
export function shouldAutoCloseMissingIssue() {
	return false;
}

export function detectNewTopLevelDirs(
	createdFiles,
	knownTopLevelDirs,
	allowedSubmoduleVmods = ['webview/v.mod', 'plugins/v.mod', 'plugins/adapters/v.mod']
) {
	const known = new Set(knownTopLevelDirs);
	const allowedSubmods = new Set(allowedSubmoduleVmods);
	const newTopLevelDirs = new Set();
	const newSubmodules = new Set();

	for (const rawFile of createdFiles ?? []) {
		const file = String(rawFile).replace(/\\/g, '/').replace(/^\.\//, '');
		if (!file) {
			continue;
		}
		if (file.includes('/')) {
			const top = file.split('/')[0];
			if (top && !known.has(top)) {
				newTopLevelDirs.add(top);
			}
			if (file.endsWith('/v.mod') && !allowedSubmods.has(file)) {
				newSubmodules.add(file);
			}
		}
	}

	return {
		newTopLevelDirs: [...newTopLevelDirs].sort(),
		newSubmodules: [...newSubmodules].sort(),
	};
}

export function isNonTestVSource(filePath) {
	const file = String(filePath).replace(/\\/g, '/').replace(/^\.\//, '');
	if (!file.endsWith('.v') || file.endsWith('_test.v')) {
		return false;
	}
	if (file.startsWith('examples/') || file.startsWith('benchmarks/')) {
		return false;
	}
	return true;
}

export function isTestVFile(filePath) {
	const file = String(filePath).replace(/\\/g, '/').replace(/^\.\//, '');
	return file.endsWith('_test.v');
}

export function evaluatePr(
	{ pr, git, config = VULPI_DANGER_CONFIG },
	{ warn, message }
) {
	const safePr = pr ?? {};
	const safeGit = git ?? {};
	const repoName = config?.repoName ?? VULPI_DANGER_CONFIG.repoName;
	const knownTopLevelDirs =
		config?.knownTopLevelDirs ?? VULPI_DANGER_CONFIG.knownTopLevelDirs;
	const allowedSubmoduleVmods =
		config?.allowedSubmoduleVmods ?? VULPI_DANGER_CONFIG.allowedSubmoduleVmods ?? [];

	if (isProtectedReservedPr(safePr)) {
		message(
			'Protected `@medvednikov` reserved-capability PR — exempt from automated Danger policy gates.'
		);
		return;
	}

	const title = String(safePr.title ?? '');
	const strippedBody = stripHtmlComments(safePr.body ?? '');

	if (
		!isExemptBot(safePr) &&
		!isExemptMaintainer(safePr) &&
		!hasLinkedIssue(title, strippedBody)
	) {
		warn(
			`This PR does not link an issue in \`${repoName}\` (e.g. \`Closes #123\` or \`Refs #123\` outside HTML comments). Non-maintainer PRs should link a tracking issue when applicable.`
		);
	}

	const createdFiles = Array.isArray(safeGit.created_files)
		? safeGit.created_files
		: [];
	const modifiedFiles = Array.isArray(safeGit.modified_files)
		? safeGit.modified_files
		: [];
	const deletedFiles = Array.isArray(safeGit.deleted_files)
		? safeGit.deleted_files
		: [];

	const { newTopLevelDirs, newSubmodules } = detectNewTopLevelDirs(
		createdFiles,
		knownTopLevelDirs,
		allowedSubmoduleVmods
	);
	const flaggedEntries = [...new Set([...newTopLevelDirs, ...newSubmodules])];
	if (flaggedEntries.length > 0) {
		warn(
			`This PR introduces an unapproved top-level directory or nested \`*/v.mod\` (${flaggedEntries.map((item) => `\`${item}\``).join(', ')}). Per \`ENGINEERING_STANDARDS.md\`, place modules under existing canonical directories.`
		);
	}

	if (!isExemptBot(safePr) && !isExemptMaintainer(safePr) && strippedBody.trim().length < 30) {
		warn(
			'Please add a short description explaining what this PR changes, why it is needed, and how it was verified.'
		);
	}

	const touchedFiles = [...new Set([...createdFiles, ...modifiedFiles])];
	const allChangedFiles = [...new Set([...touchedFiles, ...deletedFiles])];
	const additions = Number(safePr.additions ?? 0);
	const deletions = Number(safePr.deletions ?? 0);
	const totalLines =
		(Number.isFinite(additions) ? additions : 0) +
		(Number.isFinite(deletions) ? deletions : 0);
	if (totalLines > 800 || allChangedFiles.length > 20) {
		warn(
			`This PR is large (${totalLines} lines changed across ${allChangedFiles.length} files). Smaller, focused PRs are easier to review and less likely to hit V compiler memory limits.`
		);
	}

	const nonTestVFiles = touchedFiles.filter(isNonTestVSource);
	const testVFiles = touchedFiles.filter(isTestVFile);
	if (nonTestVFiles.length > 0 && testVFiles.length === 0) {
		warn(
			'This PR modifies V source files without adding or updating any `*_test.v` file. Please add focused tests covering the changed behavior.'
		);
	}
	if (nonTestVFiles.length > 0) {
		message(
			'Reminder: run `python3 tools/audit_public_docs.py --summary` (`missing_public_docs=0`) and `v fmt -verify` on changed `.v` files.'
		);
	}
}

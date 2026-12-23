import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import {
	VULPI_DANGER_CONFIG,
	VULPI_KNOWN_TOP_LEVEL_DIRS,
	detectNewTopLevelDirs,
	evaluatePr,
	hasLinkedIssue,
	isExemptBot,
	isExemptMaintainer,
	isProtectedReservedPr,
	resolveDangerConfig,
	shouldAutoCloseMissingIssue,
	stripHtmlComments,
} from './danger-core.mjs';

function runEval(prOverrides = {}, gitOverrides = {}, config = VULPI_DANGER_CONFIG) {
	const fails = [];
	const warnings = [];
	const messages = [];

	evaluatePr(
		{
			pr: {
				number: 42,
				title: 'ipc: tighten origin validation',
				body: 'Closes #41\n\nValidated locally under systemd-run with VJOBS=1.',
				user: { login: 'contributor', type: 'User' },
				author_association: 'CONTRIBUTOR',
				additions: 20,
				deletions: 5,
				...prOverrides,
			},
			git: {
				created_files: [],
				modified_files: ['ipc/ipc.v', 'ipc/ipc_test.v'],
				deleted_files: [],
				...gitOverrides,
			},
			config,
		},
		{
			fail: (text) => fails.push(text),
			warn: (text) => warnings.push(text),
			message: (text) => messages.push(text),
		}
	);

	return { fails, warnings, messages };
}

test('strips HTML comments before evaluating body content', () => {
	const stripped = stripHtmlComments('<!-- Closes #123 -->\nCloses #');
	assert.equal(stripped.trim(), 'Closes #');
	assert.equal(hasLinkedIssue('docs: update readme', stripped), false);
});

test('warns (never fails or auto-closes) when non-maintainer PR lacks an issue link', () => {
	const res = runEval({
		title: 'ipc: add helper',
		body: 'Added a helper function with full unit tests and verified locally.',
		user: { login: 'external-contributor', type: 'User' },
	});
	assert.equal(res.fails.length, 0);
	assert.ok(res.warnings.some((w) => w.includes('does not link an issue')));
	assert.equal(
		shouldAutoCloseMissingIssue({
			eventAction: 'opened',
			pr: { user: { login: 'external-contributor', type: 'User' }, body: 'No issue' },
		}),
		false
	);
});

test('passes issue check for valid closing/reference keywords', () => {
	for (const body of [
		'Closes #123\n\nImplemented helper and ran local tests.',
		'Refs #456\n\nImplemented helper and ran local tests.',
		'Part of vulpi-apps/vulpi#77 after design review; tests pass.',
		'Resolves https://github.com/vulpi-apps/vulpi/issues/12 with tests.',
	]) {
		const res = runEval({ body });
		assert.equal(res.fails.length, 0);
		assert.equal(res.warnings.length, 0, `unexpected warning for: ${body}`);
	}
});

test('exempts org owners/maintainers (@medvednikov, @ulises-jeremias) from issue warnings and auto-close', () => {
	for (const login of ['medvednikov', 'ulises-jeremias']) {
		const pr = {
			number: 99,
			title: 'feat: native update',
			body: 'Short body',
			user: { login, type: 'User' },
			author_association: 'MEMBER',
		};
		assert.equal(isExemptMaintainer(pr), true);
		assert.equal(shouldAutoCloseMissingIssue({ eventAction: 'opened', pr }), false);
		const res = runEval(pr);
		assert.equal(res.fails.length, 0);
		assert.equal(res.warnings.length, 0);
	}
});

test('exempts protected @medvednikov PRs #6 and #8 completely', () => {
	for (const [number, ref] of [
		[6, 'feat/linux-system-tray'],
		[8, 'feat/native-menus-desktop'],
	]) {
		const pr = {
			number,
			title: 'feat(webview): reserved capability',
			body: '',
			head: { ref },
			base: { repo: { full_name: 'vulpi-apps/vulpi' } },
			user: { login: 'medvednikov', type: 'User' },
		};
		assert.equal(isProtectedReservedPr(pr), true);
		assert.equal(shouldAutoCloseMissingIssue({ eventAction: 'opened', pr }), false);
		const res = runEval(pr, { created_files: ['experimental_tray/mod.v'], modified_files: ['webview/webview.v'] });
		assert.equal(res.fails.length, 0);
		assert.equal(res.warnings.length, 0);
		assert.equal(res.messages.length, 1);
		assert.match(res.messages[0], /@medvednikov/);
	}
});

test('enumerates all 20 canonical vulpi top-level directories including fuzz, schemas, skills, tools, and assets', () => {
	for (const dir of [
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
	]) {
		assert.ok(VULPI_KNOWN_TOP_LEVEL_DIRS.includes(dir), `missing knownTopLevelDir: ${dir}`);
	}

	const ok = detectNewTopLevelDirs(
		[
			'.clusterfuzzlite/build.sh',
			'fuzz/origin_fuzz.v',
			'schemas/v1/vulpi.config.schema.json',
			'skills/vulpi/SKILL.md',
			'tools/audit_public_docs.vsh',
			'assets/vulpi-logo.svg',
			'webview/v.mod',
			'plugins/v.mod',
			'plugins/adapters/v.mod',
			'runtime/webview_backend.v',
		],
		VULPI_DANGER_CONFIG.knownTopLevelDirs,
		VULPI_DANGER_CONFIG.allowedSubmoduleVmods
	);
	assert.deepEqual(ok.newTopLevelDirs, []);
	assert.deepEqual(ok.newSubmodules, []);
});

test('warns on unapproved top-level directories and unallowlisted nested v.mod', () => {
	const resNewDir = runEval(
		{},
		{
			created_files: ['unapproved_dir/mod.v', 'unapproved_dir/mod_test.v'],
			modified_files: [],
		}
	);
	assert.ok(resNewDir.warnings.some((w) => w.includes('`unapproved_dir`')));

	const resNestedVmod = runEval(
		{},
		{
			created_files: ['plugins/new_mod/v.mod', 'plugins/new_mod/mod_test.v'],
			modified_files: [],
		}
	);
	assert.ok(resNestedVmod.warnings.some((w) => w.includes('`plugins/new_mod/v.mod`')));
});

test('warns on oversized PRs and V edits missing *_test.v', () => {
	const resLarge = runEval({ additions: 700, deletions: 150 });
	assert.ok(resLarge.warnings.some((w) => w.includes('850 lines changed')));

	const resNoTests = runEval({}, { created_files: [], modified_files: ['ipc/ipc.v'] });
	assert.ok(resNoTests.warnings.some((w) => w.includes('*_test.v')));
	assert.ok(resNoTests.messages.some((m) => m.includes('audit_public_docs.vsh')));
});

test('resolves org repo configs and exempts bots', () => {
	const dotGithub = resolveDangerConfig('vulpi-apps/.github');
	assert.equal(dotGithub.repoName, 'vulpi-apps/.github');
	assert.ok(dotGithub.knownTopLevelDirs.includes('assets'));
	assert.equal(resolveDangerConfig('vulpi-apps/conformance').repoName, 'vulpi-apps/conformance');
	assert.equal(resolveDangerConfig('unknown/repo').repoName, 'vulpi-apps/vulpi');
	assert.equal(isExemptBot({ user: { login: 'dependabot[bot]', type: 'Bot' } }), true);
});

test('dangerfile.js stays fork-safe without child_process or PR head file reads', () => {
	const here = path.dirname(fileURLToPath(import.meta.url));
	const dangerfilePath = path.resolve(here, 'dangerfile.js');
	const src = fs.readFileSync(dangerfilePath, 'utf8');
	assert.doesNotMatch(src, /child_process/);
	assert.doesNotMatch(src, /execSync|spawnSync|execFile/);
	assert.doesNotMatch(src, /readFileSync/);
});

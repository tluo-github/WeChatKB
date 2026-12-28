import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import {
  buildWindowsManifest,
  buildWindowsPlan,
  parsePropsVersion,
  verifyLocalSetup,
  verifyPublic,
} from './upload-windows.mjs';

const sha = (text) => createHash('sha256').update(text).digest('hex');

test('parsePropsVersion 读取 Directory.Build.props 版本号', () => {
  assert.equal(parsePropsVersion('<PropertyGroup><Version>1.2.0</Version></PropertyGroup>'), '1.2.0');
  assert.throws(() => parsePropsVersion('<PropertyGroup><Version>1.2</Version></PropertyGroup>'));
});

test('verifyLocalSetup 核对 WeChatKB Setup.exe 与 .sha256', () => {
  const dir = mkdtempSync(join(tmpdir(), 'wechatkb-upload-win-test-'));
  try {
    const exe = join(dir, 'WeChatKB-1.2.0-win-x64-Setup.exe');
    writeFileSync(exe, 'setup-exe-bytes');
    const expected = sha('setup-exe-bytes');
    writeFileSync(`${exe}.sha256`, `${expected}  WeChatKB-1.2.0-win-x64-Setup.exe\n`);

    const setup = verifyLocalSetup({ dir, version: '1.2.0' });
    assert.equal(setup.sha256, expected);
    assert.equal(setup.size, 'setup-exe-bytes'.length);

    writeFileSync(`${exe}.sha256`, `${'f'.repeat(64)}  WeChatKB-1.2.0-win-x64-Setup.exe\n`);
    assert.throws(() => verifyLocalSetup({ dir, version: '1.2.0' }), /SHA-256 对不上/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('buildWindowsManifest 与 buildWindowsPlan 对齐在音闻统一契约', async () => {
  const setupSha = sha('setup');
  const manifest = buildWindowsManifest({
    version: '1.2.0',
    notes: '支持在线更新',
    pubDate: '2026-12-28T04:00:00.000Z',
    sha256: setupSha,
    size: 512,
  });
  assert.equal(
    manifest.url,
    'https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-windows-x64-setup.exe'
  );
  assert.equal(manifest.download_page, 'https://zaiyinwen.com/apps/wechatkb/');

  const plan = buildWindowsPlan({
    host: 'root@47.101.149.240',
    version: '1.2.0',
    setup: { file: '/tmp/WeChatKB-1.2.0-win-x64-Setup.exe', sha256: setupSha },
    manifest: { file: '/tmp/windows-x86_64.json', sha256: sha('json') },
  });

  assert.deepEqual(
    plan.steps.map((s) => [s.stage, s.remotePath, s.publicUrl]),
    [
      [
        1,
        'oss:wechatkb/latest/wechatkb-windows-x64-setup.exe',
        'https://zaiyinwen.com/releases/wechatkb/wechatkb-windows-x64-setup.exe',
      ],
      [
        2,
        'oss:wechatkb/wechatkb-1.2.0-windows-x64-setup.exe',
        'https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-windows-x64-setup.exe',
      ],
      [
        3,
        '/srv/zaiyinwen/updates/wechatkb/windows-x86_64.json',
        'https://zaiyinwen.com/updates/wechatkb/windows-x86_64.json',
      ],
    ]
  );

  await verifyPublic(plan, manifest, async (url, opts) => {
    if (opts?.method === 'HEAD') {
      return { ok: true, status: 200, headers: new Headers({ 'content-length': '512' }) };
    }
    return { ok: true, status: 200, json: async () => manifest };
  });
});

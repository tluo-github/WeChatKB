import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import {
  buildManifest,
  buildRemoteSwapCommand,
  buildUploadPlan,
  executeUploadPlan,
  parsePlistMeta,
  verifyLocalArtifacts,
  verifyPublic,
} from './upload-mac.mjs';

const sha = (text) => createHash('sha256').update(text).digest('hex');

test('parsePlistMeta 读取版本与构建号', () => {
  const xml = `
    <dict>
      <key>CFBundleShortVersionString</key>
      <string>1.2.0</string>
      <key>CFBundleVersion</key>
      <string>18</string>
    </dict>
  `;
  assert.deepEqual(parsePlistMeta(xml), { version: '1.2.0', build: 18 });
});

test('verifyLocalArtifacts 支持独立 .sha256 与 SHA256SUMS-<版本>.txt 并拦截篡改', () => {
  const dir = mkdtempSync(join(tmpdir(), 'wechatkb-upload-mac-test-'));
  try {
    const arm = join(dir, 'WeChatKB-1.2.0-arm64.dmg');
    const x64 = join(dir, 'WeChatKB-1.2.0-x86_64.dmg');
    writeFileSync(arm, 'arm64-dmg-bytes');
    writeFileSync(x64, 'x86_64-dmg-bytes');
    const armSha = sha('arm64-dmg-bytes');
    const x64Sha = sha('x86_64-dmg-bytes');
    writeFileSync(`${arm}.sha256`, `${armSha}  WeChatKB-1.2.0-arm64.dmg\n`);
    writeFileSync(`${x64}.sha256`, `${x64Sha}  WeChatKB-1.2.0-x86_64.dmg\n`);

    const items = verifyLocalArtifacts({ dir, version: '1.2.0' });
    assert.equal(items.length, 2);
    assert.equal(items[0].sha256, armSha);
    assert.equal(items[1].sha256, x64Sha);

    writeFileSync(`${arm}.sha256`, `${'0'.repeat(64)}  WeChatKB-1.2.0-arm64.dmg\n`);
    assert.throws(() => verifyLocalArtifacts({ dir, version: '1.2.0' }), /校验不一致/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('buildManifest 与 buildUploadPlan 严格按三阶段原子顺序生成路径', async () => {
  const armSha = sha('arm');
  const x64Sha = sha('x64');
  const mArm = buildManifest({
    version: '1.2.0',
    build: 18,
    notes: '测试更新',
    pubDate: '2026-12-28T04:00:00.000Z',
    arch: 'arm64',
    sha256: armSha,
    size: 100,
  });
  assert.equal(mArm.url, 'https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-macos-arm64.dmg');
  assert.equal(mArm.download_page, 'https://zaiyinwen.com/apps/wechatkb/');

  const mX64 = buildManifest({
    version: '1.2.0',
    build: 18,
    notes: '测试更新',
    pubDate: '2026-12-28T04:00:00.000Z',
    arch: 'x86_64',
    sha256: x64Sha,
    size: 200,
  });

  const plan = buildUploadPlan({
    host: 'root@47.101.149.240',
    version: '1.2.0',
    artifacts: [
      { arch: 'arm64', localFile: '/tmp/arm.dmg', sha256: armSha, size: 100 },
      { arch: 'x86_64', localFile: '/tmp/x64.dmg', sha256: x64Sha, size: 200 },
    ],
    manifestFiles: [
      { arch: 'arm64', localPath: '/tmp/darwin-arm64.json', sha256: sha('m1'), manifest: mArm },
      { arch: 'x86_64', localPath: '/tmp/darwin-x86_64.json', sha256: sha('m2'), manifest: mX64 },
    ],
  });

  assert.deepEqual(
    plan.steps.map((s) => [s.stage, s.remotePath]),
    [
      [1, 'oss:wechatkb/latest/wechatkb-macos-arm64.dmg'],
      [1, 'oss:wechatkb/latest/wechatkb-macos-x86_64.dmg'],
      [2, 'oss:wechatkb/wechatkb-1.2.0-macos-arm64.dmg'],
      [2, 'oss:wechatkb/wechatkb-1.2.0-macos-x86_64.dmg'],
      [3, '/srv/zaiyinwen/updates/wechatkb/darwin-arm64.json'],
      [3, '/srv/zaiyinwen/updates/wechatkb/darwin-x86_64.json'],
    ]
  );

  const swap = buildRemoteSwapCommand({
    sha256: armSha,
    tempPath: '/srv/a.upload',
    remotePath: '/srv/a',
  });
  assert.match(swap, /sha256sum --check --status/);
  assert.match(swap, /chmod 644/);
  assert.match(swap, /mv '\/srv\/a\.upload' '\/srv\/a'/);
  // 安装包发到 OSS，由服务器上的 zy-publish 核对
  assert.equal(
    buildRemoteSwapCommand({ sha256: 'a'.repeat(64), tempPath: '/srv/t', remotePath: 'oss:wechatkb/wechatkb-1.2.0-macos-arm64.dmg' }),
    `zy-publish '/srv/t' ${'a'.repeat(64)} 'wechatkb/wechatkb-1.2.0-macos-arm64.dmg'`
  );

  // dryRun 不触发外部命令
  let called = 0;
  executeUploadPlan(plan, { dryRun: true, exec: () => { called += 1; } });
  assert.equal(called, 0);

  // verifyPublic 核对清单与 HEAD 大小
  await verifyPublic(
    plan,
    [
      { arch: 'arm64', manifest: mArm },
      { arch: 'x86_64', manifest: mX64 },
    ],
    async (url, opts) => {
      if (opts?.method === 'HEAD') {
        const size = url.includes('arm64') ? '100' : '200';
        return { ok: true, status: 200, headers: new Headers({ 'content-length': size }) };
      }
      return {
        ok: true,
        status: 200,
        json: async () => (url.includes('arm64') ? mArm : mX64),
      };
    }
  );
});

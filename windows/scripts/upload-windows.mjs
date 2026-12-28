#!/usr/bin/env node
// 微信流（WeChatKB）Windows 安装包在音闻官网原子上传脚本（零第三方依赖）。
// 在 Mac 上运行：先从 GitHub Actions 下载 WeChatKB-<版本>-win-x64 产物，再按三阶段原子上传：
//   1. 固定下载页文件 OSS software/wechatkb/latest/wechatkb-windows-x64-setup.exe
//   2. 带版本号更新包 OSS software/wechatkb/wechatkb-<版本>-windows-x64-setup.exe
//   3. 最后原子替换 /srv/zaiyinwen/updates/wechatkb/windows-x86_64.json

import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  buildRemoteSwapCommand,
  buildTempPath,
  DEFAULT_HOST,
  DOWNLOAD_PAGE_URL,
  parseArgs,
  parseSHA256Sums,
  PUBLIC_PACKAGE_BASE_URL,
  PUBLIC_RELEASES_BASE_URL,
  PUBLIC_UPDATE_BASE_URL,
  REMOTE_PACKAGE_DIR,
  REMOTE_RELEASES_DIR,
  REMOTE_UPDATE_DIR,
  SLUG,
  validateHost,
  validateSHA256,
} from '../../macos/Scripts/upload-mac.mjs';

const FIXED_NAME = `${SLUG}-windows-x64-setup.exe`;
const MANIFEST_NAME = 'windows-x86_64.json';

/** Windows 客户端清单只收三段版本号「1.2.3」 */
export function validateWindowsVersion(raw) {
  const version = String(raw ?? '').trim().replace(/^[vV]/, '');
  if (!/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(version)) {
    throw new Error(`版本号要写成 1.2.3 这样，当前为：${raw}`);
  }
  return version;
}

export function parsePropsVersion(xml) {
  const match = xml.match(/<Version>([^<]+)<\/Version>/);
  if (!match) throw new Error('无法从 Directory.Build.props 读取 Version。');
  return validateWindowsVersion(match[1]);
}

export const sha256Of = (file) =>
  createHash('sha256').update(readFileSync(file)).digest('hex');

/** 核对本地安装包与 .sha256 或 SHA256SUMS.txt */
export function verifyLocalSetup({ dir, version }) {
  const cleanVersion = validateWindowsVersion(version);
  const name = `WeChatKB-${cleanVersion}-win-x64-Setup.exe`;
  const file = join(dir, name);
  if (!existsSync(file)) {
    throw new Error(
      `找不到安装包：${file}（请先从 GitHub Actions 下载 WeChatKB-${cleanVersion}-win-x64 产物）`
    );
  }

  let expected = null;
  for (const sumFile of [`${name}.sha256`, 'SHA256SUMS.txt', `SHA256SUMS-${cleanVersion}.txt`]) {
    const p = join(dir, sumFile);
    if (!existsSync(p)) continue;
    const parsed = parseSHA256Sums(readFileSync(p, 'utf8'));
    if (parsed[name]) {
      expected = parsed[name];
      break;
    }
  }
  if (!expected) {
    throw new Error(`找不到 ${name} 的 SHA-256 校验文件（${name}.sha256 或 SHA256SUMS.txt）。`);
  }

  const actual = sha256Of(file);
  if (actual !== expected) {
    throw new Error(`${name} 的 SHA-256 对不上（期望 ${expected}，实际 ${actual}）。`);
  }
  const { size, mtime } = statSync(file);
  return { file, sha256: actual, size, mtime };
}

export function buildWindowsManifest({ version, build, notes, pubDate, sha256, size }) {
  const cleanVersion = validateWindowsVersion(version);
  return {
    version: cleanVersion,
    ...(Number.isInteger(build) && build > 0 ? { build } : {}),
    notes: String(notes ?? ''),
    pub_date: pubDate,
    url: `${PUBLIC_PACKAGE_BASE_URL}${SLUG}-${cleanVersion}-windows-x64-setup.exe`,
    sha256: validateSHA256(sha256),
    size,
    download_page: DOWNLOAD_PAGE_URL,
  };
}

/** 三阶段原子上传计划，清单永远排最后 */
export function buildWindowsPlan({ host, version, setup, manifest }) {
  const cleanVersion = validateWindowsVersion(version);
  const step = (stage, file, sha256, remotePath, publicUrl) => {
    const tempPath = buildTempPath(remotePath, sha256);
    return {
      stage,
      file,
      sha256,
      remotePath,
      tempPath,
      publicUrl,
      swap: buildRemoteSwapCommand({ sha256, tempPath, remotePath }),
    };
  };
  const versioned = `${SLUG}-${cleanVersion}-windows-x64-setup.exe`;
  return {
    host: validateHost(host),
    mkdir: `mkdir -p '${REMOTE_UPDATE_DIR}'`,
    steps: [
      step(
        1,
        setup.file,
        setup.sha256,
        `${REMOTE_RELEASES_DIR}/${FIXED_NAME}`,
        PUBLIC_RELEASES_BASE_URL + FIXED_NAME
      ),
      step(
        2,
        setup.file,
        setup.sha256,
        `${REMOTE_PACKAGE_DIR}/${versioned}`,
        PUBLIC_PACKAGE_BASE_URL + versioned
      ),
      step(
        3,
        manifest.file,
        manifest.sha256,
        `${REMOTE_UPDATE_DIR}/${MANIFEST_NAME}`,
        PUBLIC_UPDATE_BASE_URL + MANIFEST_NAME
      ),
    ],
  };
}

/** 任一步失败即抛错停下，后面的步骤（尤其是换清单）不会执行 */
export function executeWindowsPlan(plan, exec = execFileSync) {
  const remote = (script) =>
    exec('ssh', ['-o', 'BatchMode=yes', plan.host, 'sh -s'], {
      input: `${script}\n`,
      stdio: ['pipe', 'inherit', 'inherit'],
    });
  remote(plan.mkdir);
  for (const s of plan.steps) {
    console.log(`[${s.stage}/3] 上传 ${basename(s.file)} → ${s.remotePath}`);
    exec(
      'scp',
      ['-q', '-o', 'BatchMode=yes', `./${basename(s.file)}`, `${plan.host}:${s.tempPath}`],
      { cwd: dirname(s.file), stdio: 'inherit' }
    );
    remote(s.swap);
  }
}

/** 上传后从公网核对：清单内容一致，两个安装包大小对得上 */
export async function verifyPublic(plan, manifest, get = fetch) {
  const resp = await get(plan.steps[2].publicUrl, { cache: 'no-store' });
  if (!resp.ok) {
    throw new Error(`公网清单返回 HTTP ${resp.status}：${plan.steps[2].publicUrl}`);
  }
  const live = await resp.json();
  if (live.version !== manifest.version || live.sha256 !== manifest.sha256) {
    throw new Error('公网上的清单和刚上传的不一致。');
  }
  for (const s of plan.steps.slice(0, 2)) {
    const head = await get(s.publicUrl, { method: 'HEAD', cache: 'no-store' });
    const length = Number(head.headers.get('content-length'));
    if (!head.ok || length !== manifest.size) {
      throw new Error(
        `公网安装包不对（HTTP ${head.status}，${length} 字节）：${s.publicUrl}`
      );
    }
  }
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.help) {
    console.log(`用法：node windows/scripts/upload-windows.mjs --notes "本版更新说明" [选项]

  --version <ver>  默认读 windows/Directory.Build.props
  --build <num>    构建号，可不填
  --dir <path>     默认 ~/Documents/安装包/微信流/<版本>/windows
  --host <u@h>     默认环境变量 DEPLOY_HOST 或 ${DEFAULT_HOST}
  --dry-run        只核对本地包、打印清单和计划，不连服务器`);
    return;
  }
  if (opts.build !== null && !(Number.isInteger(opts.build) && opts.build > 0)) {
    throw new Error('--build 必须为正整数。');
  }
  const winRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
  const version = opts.version
    ? validateWindowsVersion(opts.version)
    : parsePropsVersion(readFileSync(join(winRoot, 'Directory.Build.props'), 'utf8'));
  const dir = opts.dir
    ? resolve(opts.dir)
    : join(homedir(), 'Documents', '安装包', '微信流', version, 'windows');
  const setup = verifyLocalSetup({ dir, version });
  if (!opts.notes.trim() && !opts.dryRun) {
    throw new Error('请用 --notes 写一句更新说明，用户会在更新弹窗里看到。');
  }

  const manifest = buildWindowsManifest({
    version,
    build: opts.build,
    notes: opts.notes,
    pubDate: new Date().toISOString(),
    sha256: setup.sha256,
    size: setup.size,
  });
  const temp = mkdtempSync(join(tmpdir(), 'wechatkb-upload-win-'));
  try {
    const file = join(temp, MANIFEST_NAME);
    writeFileSync(file, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
    const plan = buildWindowsPlan({
      host: opts.host,
      version,
      setup,
      manifest: { file, sha256: sha256Of(file) },
    });
    console.log(
      `安装包：${setup.file}\n打包时间：${setup.mtime.toLocaleString('zh-CN')}\n目标：${plan.host}\n清单：${JSON.stringify(manifest, null, 2)}`
    );
    if (opts.dryRun) {
      for (const s of plan.steps) {
        console.log(`[${s.stage}/3] ${basename(s.file)} → ${s.remotePath}\n      ${s.publicUrl}`);
      }
      console.log('[dry-run] 没有连接服务器。');
      return;
    }
    executeWindowsPlan(plan);
    await verifyPublic(plan, manifest);
    console.log(`微信流 ${version} Windows 版已上线，公网核对通过：${DOWNLOAD_PAGE_URL}`);
  } finally {
    rmSync(temp, { recursive: true, force: true });
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch((err) => {
    console.error(`上传失败：${err.message}`);
    process.exitCode = 1;
  });
}

#!/usr/bin/env node
// 微信流（WeChatKB）Mac 双架构（arm64 / x86_64）在音闻官网原子上传脚本（零第三方依赖）。
// 严格遵循 docs/website-distribution-contract.md 的三阶段原子顺序：
//   1. 固定下载页文件发到 OSS software/wechatkb/latest/wechatkb-macos-{arm64,x86_64}.dmg
//   2. 带版本号更新包发到 OSS software/wechatkb/wechatkb-<版本>-macos-{arm64,x86_64}.dmg
//   3. 最后原子替换 darwin-arm64.json / darwin-x86_64.json（清单一换，客户端即发现新版）
// 安装包放 OSS（下载不走网站服务器）：先传到服务器临时目录，由服务器上的 zy-publish 核对 SHA-256、经内网发到 OSS；清单仍放网站。
// remotePath 以 oss: 开头的是 OSS 上的位置。规范见 zaiyinwen 仓库 docs/software-distribution.md。

import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

export const DEFAULT_HOST = 'root@47.101.149.240';
export const SLUG = 'wechatkb';
export const REMOTE_RELEASES_DIR = `oss:${SLUG}/latest`;
export const REMOTE_PACKAGE_DIR = `oss:${SLUG}`;
export const REMOTE_UPDATE_DIR = `/srv/zaiyinwen/updates/${SLUG}`;
export const PUBLIC_RELEASES_BASE_URL = `https://zaiyinwen.com/releases/${SLUG}/`;
export const PUBLIC_PACKAGE_BASE_URL = `https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/${SLUG}/`;
export const PUBLIC_UPDATE_BASE_URL = `https://zaiyinwen.com/updates/${SLUG}/`;
export const DOWNLOAD_PAGE_URL = `https://zaiyinwen.com/apps/${SLUG}/`;
export const ARCHS = ['arm64', 'x86_64'];

const HOST_PATTERN = /^[a-zA-Z0-9_.-]+@[a-zA-Z0-9.-]+$/;
const SHA256_PATTERN = /^[a-f0-9]{64}$/;
const VERSION_PATTERN = /^[0-9A-Za-z._+-]+$/;

/** 从 macos/Resources/Info.plist 解析 CFBundleShortVersionString 与 CFBundleVersion */
export function parsePlistMeta(plistXml) {
  const shortMatch = plistXml.match(
    /<key>CFBundleShortVersionString<\/key>\s*<string>([^<]+)<\/string>/
  );
  const buildMatch = plistXml.match(
    /<key>CFBundleVersion<\/key>\s*<string>([^<]+)<\/string>/
  );
  if (!shortMatch || !buildMatch) {
    throw new Error('无法从 Info.plist 读取 CFBundleShortVersionString 或 CFBundleVersion。');
  }
  const version = validateVersion(shortMatch[1]);
  const build = Number.parseInt(buildMatch[1].trim(), 10);
  if (!Number.isInteger(build) || build <= 0) {
    throw new Error(`Info.plist 中的 CFBundleVersion 无效：${buildMatch[1]}`);
  }
  return { version, build };
}

/** 校验并规范化版本号（去除前导 v/V，禁止空白与路径穿越） */
export function validateVersion(rawVersion) {
  const trimmed = String(rawVersion ?? '').trim().replace(/^[vV]/, '');
  if (!trimmed || !VERSION_PATTERN.test(trimmed) || trimmed.includes('..')) {
    throw new Error(`版本号格式无效：${rawVersion}`);
  }
  return trimmed;
}

/** 校验 DEPLOY_HOST 格式（user@host） */
export function validateHost(host) {
  const value = String(host ?? '').trim();
  if (!HOST_PATTERN.test(value)) {
    throw new Error(`DEPLOY_HOST 格式应为 user@host，当前为：${host}`);
  }
  return value;
}

/** 校验 64 位小写十六进制 SHA-256 */
export function validateSHA256(sha256) {
  const value = String(sha256 ?? '').trim();
  if (!SHA256_PATTERN.test(value)) {
    throw new Error(`SHA-256 必须为 64 位小写十六进制字符串，当前为：${sha256}`);
  }
  return value;
}

/** 解析 SHA256 校验文件内容（支持 `<hash>  <file>` 与 `<hash> *<file>` 两种格式） */
export function parseSHA256Sums(content) {
  const result = {};
  for (const rawLine of String(content ?? '').split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || line.startsWith('#')) continue;
    const match = line.match(/^([a-fA-F0-9]{64})[ \t]+\*?(.+)$/);
    if (!match) continue;
    const hash = match[1].toLowerCase();
    let fileName = match[2].trim();
    if (fileName.startsWith('./')) {
      fileName = fileName.slice(2);
    }
    if (!fileName) continue;
    result[fileName] = hash;
  }
  return result;
}

/** 使用 Node 内置 crypto 计算文件 SHA-256（小写十六进制） */
export function computeFileSHA256(filePath) {
  const hash = createHash('sha256').update(readFileSync(filePath)).digest('hex');
  return validateSHA256(hash);
}

/** 解析命令行参数 */
export function parseArgs(argv, env = process.env) {
  const opts = {
    version: null,
    build: null,
    notes: '',
    dir: null,
    host: env.DEPLOY_HOST ?? DEFAULT_HOST,
    dryRun: false,
    help: false,
  };

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--dry-run') {
      opts.dryRun = true;
    } else if (arg === '-h' || arg === '--help') {
      opts.help = true;
    } else if (
      arg === '--version' ||
      arg === '--build' ||
      arg === '--notes' ||
      arg === '--dir' ||
      arg === '--host'
    ) {
      const value = argv[i + 1];
      if (value === undefined) {
        throw new Error(`参数 ${arg} 缺少取值。`);
      }
      i += 1;
      if (arg === '--version') opts.version = value;
      else if (arg === '--build') opts.build = Number.parseInt(value, 10);
      else if (arg === '--notes') opts.notes = value;
      else if (arg === '--dir') opts.dir = value;
      else if (arg === '--host') opts.host = value;
    } else {
      throw new Error(`未知参数：${arg}`);
    }
  }
  return opts;
}

/** 从目录中收集可用校验值（优先 SHA256SUMS-<版本>.txt / SHA256SUMS.txt，回退各包独立 .sha256） */
function loadExpectedSums(dir, version, fileNames) {
  const sums = {};
  for (const candidate of [`SHA256SUMS-${version}.txt`, 'SHA256SUMS.txt']) {
    const p = join(dir, candidate);
    if (existsSync(p)) {
      Object.assign(sums, parseSHA256Sums(readFileSync(p, 'utf8')));
    }
  }
  for (const fileName of fileNames) {
    if (sums[fileName]) continue;
    const perFile = join(dir, `${fileName}.sha256`);
    if (existsSync(perFile)) {
      Object.assign(sums, parseSHA256Sums(readFileSync(perFile, 'utf8')));
    }
  }
  return sums;
}

/** 核对本地双架构 DMG 与校验文件 */
export function verifyLocalArtifacts({
  dir,
  version,
  expectedSums = null,
  computeSha256 = computeFileSHA256,
}) {
  const cleanVersion = validateVersion(version);
  const fileNames = ARCHS.map((arch) => `WeChatKB-${cleanVersion}-${arch}.dmg`);
  const sums = expectedSums ?? loadExpectedSums(dir, cleanVersion, fileNames);

  const artifacts = [];
  for (const arch of ARCHS) {
    const localFileName = `WeChatKB-${cleanVersion}-${arch}.dmg`;
    const localFile = join(dir, localFileName);
    if (!existsSync(localFile)) {
      throw new Error(`找不到 ${arch} 安装包：${localFile}`);
    }
    const expectedHash = sums[localFileName];
    if (!expectedHash) {
      throw new Error(
        `校验文件中缺少 ${localFileName} 的 SHA-256（需要 SHA256SUMS-${cleanVersion}.txt、SHA256SUMS.txt 或 ${localFileName}.sha256）。`
      );
    }
    validateSHA256(expectedHash);

    const actualHash = validateSHA256(computeSha256(localFile));
    if (actualHash !== expectedHash) {
      throw new Error(
        `${localFileName} SHA-256 校验不一致（期望 ${expectedHash}，实际 ${actualHash}）。`
      );
    }

    const size = statSync(localFile).size;
    artifacts.push({
      arch,
      localFile,
      localFileName,
      sha256: actualHash,
      size,
    });
  }
  return artifacts;
}

/** 构造符合契约的平台更新清单 JSON 对象 */
export function buildManifest({
  version,
  build,
  notes = '',
  pubDate = new Date().toISOString(),
  arch,
  sha256,
  size,
  downloadPage = DOWNLOAD_PAGE_URL,
}) {
  if (!ARCHS.includes(arch)) {
    throw new Error(`不支持的架构：${arch}`);
  }
  const cleanVersion = validateVersion(version);
  const cleanSha256 = validateSHA256(sha256);

  const manifest = {
    version: cleanVersion,
  };
  if (Number.isInteger(build) && build > 0) {
    manifest.build = build;
  }
  manifest.notes = String(notes ?? '');
  manifest.pub_date = pubDate;
  manifest.url = `${PUBLIC_PACKAGE_BASE_URL}${SLUG}-${cleanVersion}-macos-${arch}.dmg`;
  manifest.sha256 = cleanSha256;
  if (Number.isInteger(size) && size >= 0) {
    manifest.size = size;
  }
  manifest.download_page = downloadPage;
  return manifest;
}

/** 临时文件位置：发 OSS 的先放服务器上传目录，清单放目标文件旁边 */
export function buildTempPath(remotePath, sha256) {
  const short = validateSHA256(sha256).slice(0, 12);
  return remotePath.startsWith('oss:')
    ? `/srv/zaiyinwen/upload/${short}-${remotePath.split('/').pop()}`
    : `${remotePath}.upload-${short}`;
}

/** 生成远端单步校验并原子替换（或发布到 OSS）的 shell 命令 */
export function buildRemoteSwapCommand({ sha256, tempPath, remotePath }) {
  const cleanHash = validateSHA256(sha256);
  for (const p of [tempPath, remotePath]) {
    if (!p || p.includes("'") || p.includes('\n')) {
      throw new Error(`远端路径不合法：${p}`);
    }
  }
  if (remotePath.startsWith('oss:')) {
    return `zy-publish '${tempPath}' ${cleanHash} '${remotePath.slice(4)}'`;
  }
  return [
    'set -eu',
    `printf '%s  %s\\n' '${cleanHash}' '${tempPath}' | sha256sum --check --status`,
    `chmod 644 '${tempPath}'`,
    `mv '${tempPath}' '${remotePath}'`,
  ].join('\n');
}

/**
 * 构造严格三阶段原子上传计划：
 *   1. 固定下载页文件：OSS software/wechatkb/latest/wechatkb-macos-{arm64,x86_64}.dmg
 *   2. 带版本号在线更新包：OSS software/wechatkb/wechatkb-<版本>-macos-{arm64,x86_64}.dmg
 *   3. 最后替换平台清单：/srv/zaiyinwen/updates/wechatkb/darwin-{arm64,x86_64}.json
 */
export function buildUploadPlan({ host, version, artifacts, manifestFiles }) {
  const cleanHost = validateHost(host);
  const cleanVersion = validateVersion(version);
  const steps = [];

  for (const artifact of artifacts) {
    if (!ARCHS.includes(artifact.arch)) {
      throw new Error(`不支持的架构：${artifact.arch}`);
    }
    const sha256 = validateSHA256(artifact.sha256);
    const remoteName = `${SLUG}-macos-${artifact.arch}.dmg`;
    const remotePath = `${REMOTE_RELEASES_DIR}/${remoteName}`;
    const tempPath = buildTempPath(remotePath, sha256);
    steps.push({
      stage: 1,
      kind: 'download-page-dmg',
      arch: artifact.arch,
      localPath: artifact.localFile,
      remoteDir: REMOTE_RELEASES_DIR,
      remotePath,
      tempPath,
      sha256,
      size: artifact.size,
      publicUrl: `${PUBLIC_RELEASES_BASE_URL}${remoteName}`,
      remoteVerifyAndSwapCmd: buildRemoteSwapCommand({ sha256, tempPath, remotePath }),
    });
  }

  for (const artifact of artifacts) {
    const sha256 = validateSHA256(artifact.sha256);
    const remoteName = `${SLUG}-${cleanVersion}-macos-${artifact.arch}.dmg`;
    const remotePath = `${REMOTE_PACKAGE_DIR}/${remoteName}`;
    const tempPath = buildTempPath(remotePath, sha256);
    steps.push({
      stage: 2,
      kind: 'update-dmg',
      arch: artifact.arch,
      localPath: artifact.localFile,
      remoteDir: REMOTE_PACKAGE_DIR,
      remotePath,
      tempPath,
      sha256,
      size: artifact.size,
      publicUrl: `${PUBLIC_PACKAGE_BASE_URL}${remoteName}`,
      remoteVerifyAndSwapCmd: buildRemoteSwapCommand({ sha256, tempPath, remotePath }),
    });
  }

  for (const mf of manifestFiles) {
    if (!ARCHS.includes(mf.arch)) {
      throw new Error(`不支持的清单架构：${mf.arch}`);
    }
    const sha256 = validateSHA256(mf.sha256);
    const remoteName = `darwin-${mf.arch}.json`;
    const remotePath = `${REMOTE_UPDATE_DIR}/${remoteName}`;
    const tempPath = buildTempPath(remotePath, sha256);
    steps.push({
      stage: 3,
      kind: 'update-manifest',
      arch: mf.arch,
      localPath: mf.localPath,
      remoteDir: REMOTE_UPDATE_DIR,
      remotePath,
      tempPath,
      sha256,
      publicUrl: `${PUBLIC_UPDATE_BASE_URL}${remoteName}`,
      remoteVerifyAndSwapCmd: buildRemoteSwapCommand({ sha256, tempPath, remotePath }),
    });
  }

  return {
    host: cleanHost,
    version: cleanVersion,
    mkdirCmd: `mkdir -p '${REMOTE_UPDATE_DIR}'`,
    steps,
  };
}

/** 执行上传计划；dryRun=true 时不发起任何 ssh/scp 调用 */
export function executeUploadPlan(plan, { dryRun = false, exec = execFileSync } = {}) {
  if (dryRun) {
    return { dryRun: true, executedSteps: 0 };
  }
  const remote = (script) =>
    exec('ssh', ['-o', 'BatchMode=yes', plan.host, 'sh -s'], {
      input: `${script}\n`,
      stdio: ['pipe', 'inherit', 'inherit'],
    });
  remote(plan.mkdirCmd);
  for (const step of plan.steps) {
    console.log(`[阶段 ${step.stage}/3] 上传 ${basename(step.localPath)} → ${step.remotePath}`);
    exec(
      'scp',
      ['-q', '-o', 'BatchMode=yes', step.localPath, `${plan.host}:${step.tempPath}`],
      { stdio: 'inherit' }
    );
    remote(step.remoteVerifyAndSwapCmd);
  }
  return { dryRun: false, executedSteps: plan.steps.length };
}

/** 上传后从公网核对清单内容与安装包 HEAD 大小 */
export async function verifyPublic(plan, manifestFiles, get = fetch) {
  for (const mf of manifestFiles) {
    const manifestStep = plan.steps.find(
      (s) => s.kind === 'update-manifest' && s.arch === mf.arch
    );
    const resp = await get(manifestStep.publicUrl, { cache: 'no-store' });
    if (!resp.ok) {
      throw new Error(`公网清单返回 HTTP ${resp.status}：${manifestStep.publicUrl}`);
    }
    const live = await resp.json();
    if (live.version !== mf.manifest.version || live.sha256 !== mf.manifest.sha256) {
      throw new Error(`公网清单与刚上传的不一致：${manifestStep.publicUrl}`);
    }
  }
  for (const step of plan.steps.filter((s) => s.kind !== 'update-manifest')) {
    const head = await get(step.publicUrl, { method: 'HEAD', cache: 'no-store' });
    const length = Number(head.headers.get('content-length'));
    if (!head.ok || length !== step.size) {
      throw new Error(
        `公网安装包异常（HTTP ${head.status}，${length} 字节，期望 ${step.size}）：${step.publicUrl}`
      );
    }
  }
}

function printUsage() {
  console.log(`用法：node macos/Scripts/upload-mac.mjs [选项]

选项：
  --version <ver>   指定版本号（默认从 macos/Resources/Info.plist 读取）
  --build <num>     指定构建号（默认从 macos/Resources/Info.plist 读取）
  --notes <text>    本版更新说明（写入 darwin-{arm64,x86_64}.json）
  --dir <path>      安装包目录（默认 ~/Documents/安装包/微信流/<版本>）
  --host <u@h>      目标服务器（默认环境变量 DEPLOY_HOST 或 ${DEFAULT_HOST}）
  --dry-run         仅校验本地包、生成清单并打印上传计划，不连远端服务器
  -h, --help        显示帮助`);
}

export async function runCLI(argv = process.argv.slice(2), env = process.env) {
  const opts = parseArgs(argv, env);
  if (opts.help) {
    printUsage();
    return;
  }

  const macosRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
  const plistPath = join(macosRoot, 'Resources', 'Info.plist');
  const plistMeta = parsePlistMeta(readFileSync(plistPath, 'utf8'));

  const version = validateVersion(opts.version ?? plistMeta.version);
  const build = opts.build ?? plistMeta.build;
  if (opts.build !== null && (!Number.isInteger(build) || build <= 0)) {
    throw new Error(`--build 必须为正整数，当前为：${opts.build}`);
  }
  const host = validateHost(opts.host);
  const dir = opts.dir
    ? resolve(opts.dir)
    : join(homedir(), 'Documents', '安装包', '微信流', version);

  const artifacts = verifyLocalArtifacts({ dir, version });
  if (!opts.notes.trim() && !opts.dryRun) {
    throw new Error('请用 --notes 写一句更新说明，用户会在更新弹窗里看到。');
  }
  const pubDate = new Date().toISOString();

  const tempManifestDir = opts.dryRun
    ? mkdtempSync(join(tmpdir(), 'wechatkb-upload-mac-dryrun-'))
    : null;
  const manifestOutputDir = tempManifestDir ?? dir;

  try {
    const manifestFiles = [];
    for (const artifact of artifacts) {
      const manifest = buildManifest({
        version,
        build,
        notes: opts.notes,
        pubDate,
        arch: artifact.arch,
        sha256: artifact.sha256,
        size: artifact.size,
      });
      const fileName = `darwin-${artifact.arch}.json`;
      const localPath = join(manifestOutputDir, fileName);
      writeFileSync(localPath, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
      const sha256 = computeFileSHA256(localPath);
      manifestFiles.push({
        arch: artifact.arch,
        fileName,
        localPath,
        sha256,
        manifest,
      });
    }

    const plan = buildUploadPlan({ host, version, artifacts, manifestFiles });

    if (opts.dryRun) {
      console.log(
        `[dry-run] 已校验本地双架构安装包（版本 ${version}，构建 ${build}），不连接远端服务器。`
      );
      console.log(`安装包目录：${dir}`);
      console.log(`目标主机：${plan.host}`);
      console.log('\n--- 生成的在线更新清单 ---');
      for (const mf of manifestFiles) {
        console.log(`\n[${mf.fileName}] (sha256: ${mf.sha256})`);
        console.log(JSON.stringify(mf.manifest, null, 2));
      }
      console.log('\n--- 原子上传计划（严格按顺序） ---');
      console.log(`0. ssh ${plan.host} "${plan.mkdirCmd}"`);
      plan.steps.forEach((step, idx) => {
        console.log(
          `${idx + 1}. [阶段 ${step.stage}/${step.kind}/${step.arch}] ${step.localPath} -> ${step.remotePath}`
        );
        console.log(`   临时文件：${step.tempPath}`);
        console.log(`   SHA-256：${step.sha256}`);
        console.log(`   公网地址：${step.publicUrl}`);
      });
      return plan;
    }

    executeUploadPlan(plan, { dryRun: false });
    await verifyPublic(plan, manifestFiles);
    console.log(
      `\n微信流 ${version}（build ${build}）双架构 Mac 包与更新清单已全部原子上传并公网核对通过：`
    );
    for (const step of plan.steps) {
      console.log(`  - [${step.kind}/${step.arch}] ${step.publicUrl}`);
    }
    return plan;
  } finally {
    if (tempManifestDir) {
      rmSync(tempManifestDir, { recursive: true, force: true });
    }
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  runCLI().catch((err) => {
    console.error(`上传失败：${err.message}`);
    process.exitCode = 1;
  });
}

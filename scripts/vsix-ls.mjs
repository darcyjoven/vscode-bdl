#!/usr/bin/env node
// vsix-ls.mjs —— 列出 VSIX（ZIP）内的条目，替代 `unzip -l`。
//
// 为什么不用 `unzip`：
//   - Windows 的 Git Bash **不带** unzip（bundle-vsix.yml 的 win32 job
//     实测报 "unzip: command not found"，打包产物已生成却在校验步骤挂掉）；
//   - macOS/Linux 虽然有 unzip，但版本间 `-l` 的输出格式有细微差别
//     （列宽、目录项是否带尾部 "/"，老版本 unzip 目录项不带斜杠）。
//
// 这里只解析 ZIP 的**中央目录**（End of Central Directory + Central
// Directory Header），不解压数据——列名字够用，且没有第三方依赖
// （Node 自带 zlib，够读目录）。
//
// 用法：
//   node scripts/vsix-ls.mjs <路径.vsix>            # 列全部条目（每行一个路径）
//   node scripts/vsix-ls.mjs <路径.vsix> --count    # 只输出条目总数
//
// 退出码：0 成功；1 出错（文件不存在 / 不是合法 ZIP）。
//
// 输出格式：每个条目一行，路径形如 `extension/package.json`。
// 目录条目（以 / 结尾）也列出——与 `unzip -l` 的行为一致，
// 下游的 grep 规则据此匹配。

import fs from "node:fs";

const EOCD_SIG = 0x06054b50;
const CD_SIG = 0x02014b50;
const ZIP64_EOCD_LOCATOR_SIG = 0x07064b50;
const ZIP64_EOCD_SIG = 0x06064b50;

function fail(message) {
  console.error(`[vsix-ls] ${message}`);
  process.exit(1);
}

/** 读 EOCD 之前的 ZIP64 EOCD（条目数超 65535 时才存在）。 */
function readZip64(buf, eocdOffset) {
  // ZIP64 EOCD locator 固定 20 字节，位于 EOCD 之前
  const locOffset = eocdOffset - 20;
  if (locOffset < 0) {
    return null;
  }
  if (buf.readUInt32LE(locOffset) !== ZIP64_EOCD_LOCATOR_SIG) {
    return null;
  }
  const z64Offset = Number(buf.readBigUInt64LE(locOffset + 8));
  if (z64Offset < 0 || z64Offset + 56 > buf.length) {
    return null;
  }
  if (buf.readUInt32LE(z64Offset) !== ZIP64_EOCD_SIG) {
    return null;
  }
  return {
    count: Number(buf.readBigUInt64LE(z64Offset + 32)),
    cdOffset: Number(buf.readBigUInt64LE(z64Offset + 48)),
  };
}

/** 解析中央目录，返回条目路径数组（按 ZIP 内的原始顺序）。 */
function listEntries(buf) {
  // 从尾部回扫 EOCD：注释最长 65535 字节
  const minPos = Math.max(0, buf.length - 65535 - 22);
  let eocd = -1;
  for (let i = buf.length - 22; i >= minPos; i--) {
    if (buf.readUInt32LE(i) === EOCD_SIG) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) {
    fail("不是合法的 ZIP/VSIX（找不到中央目录结束记录）");
  }

  let count = buf.readUInt16LE(eocd + 10);
  let cdOffset = buf.readUInt32LE(eocd + 16);
  const z64 = readZip64(buf, eocd);
  if (z64) {
    count = z64.count;
    cdOffset = z64.cdOffset;
  }

  const entries = [];
  let p = cdOffset;
  for (let i = 0; i < count; i++) {
    if (p + 46 > buf.length || buf.readUInt32LE(p) !== CD_SIG) {
      break; // 中央目录损坏：把已读到的部分交给调用方，不硬失败
    }
    const nameLen = buf.readUInt16LE(p + 28);
    const extraLen = buf.readUInt16LE(p + 30);
    const commentLen = buf.readUInt16LE(p + 32);
    const name = buf.toString("utf8", p + 46, p + 46 + nameLen);
    entries.push(name);
    p += 46 + nameLen + extraLen + commentLen;
  }
  return entries;
}

const args = process.argv.slice(2);
if (args.length === 0) {
  fail("用法: node scripts/vsix-ls.mjs <路径.vsix> [--count]");
}
const file = args[0];
if (!fs.existsSync(file)) {
  fail(`找不到文件：${file}`);
}
const buf = fs.readFileSync(file);
const entries = listEntries(buf);

if (args.includes("--count")) {
  console.log(entries.length);
} else {
  for (const name of entries) {
    console.log(name);
  }
}

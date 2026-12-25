import { spawnSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const buildDir = join(root, ".build");
const distDir = join(root, "dist");
const appName = "Markdown Reader.app";

function run(command, args) {
  const result = spawnSync(command, args, { stdio: "inherit", cwd: root });
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(command + " exited with " + (result.status ?? result.signal));
}

function writeAppIcon(iconset, destination) {
  const types = [
    ["icp4", "16x16"], ["ic11", "16x16@2x"], ["icp5", "32x32"], ["ic12", "32x32@2x"],
    ["ic07", "128x128"], ["ic13", "128x128@2x"], ["ic08", "256x256"], ["ic14", "256x256@2x"],
    ["ic09", "512x512"], ["ic10", "512x512@2x"]
  ];
  function header(type, size) {
    const bytes = Buffer.alloc(8);
    bytes.write(type, 0, 4, "ascii");
    bytes.writeUInt32BE(size + bytes.length, 4);
    return bytes;
  }
  const images = types.flatMap(([type, name]) => {
    const png = readFileSync(join(iconset, "icon_" + name + ".png"));
    return [header(type, png.length), png];
  });
  const data = Buffer.concat(images);
  writeFileSync(destination, Buffer.concat([header("icns", data.length), data]));
}

function build() {
  if (process.platform !== "darwin") throw new Error("Building Markdown Reader requires macOS.");
  const swift = spawnSync("/usr/bin/xcrun", ["--find", "swiftc"], { encoding: "utf8" });
  const sdk = spawnSync("/usr/bin/xcrun", ["--sdk", "macosx", "--show-sdk-path"], { encoding: "utf8" });
  if (swift.status !== 0 || sdk.status !== 0) {
    throw new Error("Install the Xcode Command Line Tools with xcode-select --install.");
  }

  mkdirSync(buildDir, { recursive: true });
  mkdirSync(distDir, { recursive: true });
  const stage = mkdtempSync(join(buildDir, "package-"));
  try {
    // Precompiled Swift and Clang modules record their absolute cache path.
    const swiftOptions = ["-sdk", sdk.stdout.trim(), "-module-cache-path", join(stage, "module-cache")];
    const app = join(stage, appName);
    const contents = join(app, "Contents");
    const resources = join(contents, "Resources");
    const destination = join(contents, "MacOS", "MarkdownReader");
    const sourceDir = join(root, "Resources");
    mkdirSync(join(contents, "MacOS"), { recursive: true });
    mkdirSync(resources);
    cpSync(join(sourceDir, "Info.plist"), join(contents, "Info.plist"));
    for (const asset of readdirSync(sourceDir).filter(name => name !== "Info.plist")) {
      cpSync(join(sourceDir, asset), join(resources, asset), { recursive: true });
    }

    const slices = [];
    for (const arch of ["arm64", "x86_64"]) {
      const binary = join(stage, "MarkdownReader-" + arch);
      run(swift.stdout.trim(), [
        ...swiftOptions, "-swift-version", "5", "-O", "-target", arch + "-apple-macosx13.0",
        "-o", binary, "Sources/main.swift"
      ]);
      slices.push(binary);
    }
    run("/usr/bin/lipo", ["-create", ...slices, "-output", destination]);

    const iconBuilder = join(stage, "make-icons");
    run(swift.stdout.trim(), [...swiftOptions, "-o", iconBuilder, "scripts/icons.swift"]);
    const iconset = join(stage, "AppIcon.iconset");
    run(iconBuilder, [iconset, join(resources, "icons")]);
    writeAppIcon(iconset, join(resources, "AppIcon.icns"));
    run("/usr/bin/plutil", ["-lint", join(contents, "Info.plist")]);
    run("/usr/bin/codesign", ["--force", "--sign", "-", app]);
    run("/usr/bin/codesign", ["--verify", "--strict", app]);

    const builtApp = join(distDir, appName);
    rmSync(builtApp, { recursive: true, force: true });
    renameSync(app, builtApp);
    console.log(builtApp);
  } finally {
    rmSync(stage, { recursive: true, force: true });
  }
}

try {
  build();
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}

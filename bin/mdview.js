#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, renameSync, rmSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const appName = "Markdown Reader.app";
const bundleID = "app.mdview.reader";
const applications = join(homedir(), "Applications");
const bundledApp = fileURLToPath(new URL("../dist/" + appName, import.meta.url));
const managedApp = join(applications, appName);
const registrationTool = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister";
const help = "Usage: mdview [--] [file.md ...]\n       mdview install [--dir directory]\n\nWithout a file, opens Markdown Reader.\nInstall copies the app to ~/Applications by default.";

function run(command, args) {
  const result = spawnSync(command, args, { stdio: "inherit" });
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(command + " exited with " + (result.status ?? result.signal));
}

function ownsBundle(path) {
  const info = spawnSync("/usr/bin/plutil", ["-extract", "CFBundleIdentifier", "raw", "-o", "-",
    join(path, "Contents", "Info.plist")], { encoding: "utf8" });
  return info.status === 0 && info.stdout.trim() === bundleID;
}

function install(directory) {
  if (!ownsBundle(bundledApp)) throw new Error("The app bundle is missing. Run npm run build from the source folder.");
  mkdirSync(directory, { recursive: true });
  const target = join(directory, appName);
  const replacing = existsSync(target);
  if (replacing && !ownsBundle(target)) throw new Error("A different app already exists at " + target);
  if (resolve(target) !== resolve(bundledApp)) {
    const stage = mkdtempSync(join(directory, ".mdview-"));
    const stagedApp = join(stage, appName);
    const previousApp = join(stage, "Previous.app");
    try {
      run("/usr/bin/ditto", [bundledApp, stagedApp]);
      run("/usr/bin/codesign", ["--verify", "--strict", stagedApp]);
      if (replacing) renameSync(target, previousApp);
      try {
        renameSync(stagedApp, target);
      } catch (error) {
        if (replacing) renameSync(previousApp, target);
        throw error;
      }
    } finally {
      // If restoring an older copy fails, preserve it at the staging path.
      if (!replacing || existsSync(target)) rmSync(stage, { recursive: true, force: true });
    }
  }
  if (resolve(directory) === resolve(applications) && existsSync(registrationTool)) {
    const registration = spawnSync(registrationTool, ["-f", target], { encoding: "utf8" });
    if (registration.status !== 0) console.error("Finder registration was unavailable. You can open the app directly.");
  }
  console.log("Installed " + target);
}

function launch(paths) {
  const files = paths.map(path => {
    const absolute = resolve(path);
    if (!existsSync(absolute) || !statSync(absolute).isFile()) throw new Error("File not found: " + path);
    return absolute;
  });
  const app = ownsBundle(managedApp) ? managedApp : bundledApp;
  if (!ownsBundle(app)) throw new Error("The app bundle is missing. Run npm run build from the source folder.");
  if (files.length) run("/usr/bin/open", ["-a", app, ...files]);
  else run("/usr/bin/open", [app]);
}

try {
  const args = process.argv.slice(2);
  if (args[0] === "--help" || args[0] === "-h") {
    console.log(help);
  } else if (process.platform !== "darwin") {
    throw new Error("Markdown Reader requires macOS.");
  } else if (args[0] === "install") {
    if (args.length !== 1 && !(args.length === 3 && args[1] === "--dir" && args[2])) throw new Error(help);
    install(args.length === 1 ? applications : resolve(args[2]));
  } else {
    launch(args[0] === "--" ? args.slice(1) : args);
  }
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}

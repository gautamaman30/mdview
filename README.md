# Markdown Reader for macOS

A native Markdown viewer with a heading outline, search, and a read-only source view. Supports Apple silicon and Intel Macs on macOS 13 or later.

## Install

Once the package is published, install it with Node.js 18 or later.

```sh
npm install -g @aman.gautam55/mdview
mdview install
```

Open a file with `mdview README.md` or choose **Open With → Markdown Reader** in Finder. The installer copies the app to `~/Applications`.

## Build from source

With the Xcode Command Line Tools installed, run `npm run build` and open `dist/Markdown Reader.app`. Run `npm pack` to build and package the app for npm.

Built with Swift and AppKit. Uses [Marked](https://github.com/markedjs/marked) for preview and [CodeMirror](https://github.com/codemirror/codemirror5) for source.

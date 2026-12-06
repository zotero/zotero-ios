#!/bin/bash

# Rebuilds the SingleFile bundles used by the share extension to save webpage snapshots.
#
# Mirrors zotero-connectors' scripts/update-single-file: single-file-core is bundled with rollup into three
# minified files, which are committed to ZShare/Assets/snapshot. Versions match the Zotero Connector so that
# snapshots saved on iOS match the ones saved on desktop.
#
# Usage: scripts/update_single_file.sh [single-file-core-version]

set -euo pipefail

SINGLE_FILE_VERSION="${1:-1.5.98}"
ROLLUP_VERSION="4.57.1"
NODE_RESOLVE_VERSION="16.0.3"
TERSER_VERSION="0.4.4"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DESTINATION_DIR="$SCRIPT_DIR/../ZShare/Assets/snapshot"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/zotero-single-file.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

cd "$WORK_DIR"
echo '{ "private": true }' > package.json
npm install --silent --ignore-scripts --no-audit --no-fund --save-exact \
    "single-file-core@$SINGLE_FILE_VERSION" \
    "rollup@$ROLLUP_VERSION" \
    "@rollup/plugin-node-resolve@$NODE_RESOLVE_VERSION" \
    "@rollup/plugin-terser@$TERSER_VERSION"

RESOLVED_VERSION="$(node -p 'require("./node_modules/single-file-core/package.json").version')"

cat > rollup.config.mjs <<'EOF'
import resolve from "@rollup/plugin-node-resolve";
import terser from "@rollup/plugin-terser";

const outputDir = process.env.SINGLE_FILE_OUTPUT_DIR;
const plugins = [resolve({ moduleDirectories: ["node_modules"] })];
const external = ["single-file-core"];

export default [
    {
        input: "single-file-core/single-file.js",
        output: { file: `${outputDir}/single-file.js`, format: "umd", name: "singlefile", plugins: [terser()] },
        plugins,
        external
    },
    {
        input: "single-file-core/single-file-bootstrap.js",
        output: { file: `${outputDir}/single-file-bootstrap.js`, format: "umd", name: "singlefileBootstrap", plugins: [terser()] },
        plugins,
        external
    },
    {
        input: "single-file-core/single-file-hooks-frames.js",
        output: { file: `${outputDir}/single-file-hooks-frames.js`, format: "iife", plugins: [terser({ mangle: { keep_fnames: true } })] },
        plugins,
        external
    }
];
EOF

OUTPUT_DIR="$WORK_DIR/output"
SINGLE_FILE_OUTPUT_DIR="$OUTPUT_DIR" npx --no-install rollup --silent --config rollup.config.mjs
cp node_modules/single-file-core/LICENSE "$OUTPUT_DIR/LICENSE"
echo "$RESOLVED_VERSION" > "$OUTPUT_DIR/single-file-version.txt"

mkdir -p "$DESTINATION_DIR"
for file in single-file.js single-file-bootstrap.js single-file-hooks-frames.js LICENSE single-file-version.txt; do
    cp "$OUTPUT_DIR/$file" "$DESTINATION_DIR/$file"
done

echo "Updated SingleFile bundles to single-file-core $RESOLVED_VERSION in $DESTINATION_DIR"

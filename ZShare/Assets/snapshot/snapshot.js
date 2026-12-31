/*
	***** BEGIN LICENSE BLOCK *****

	Copyright © 2026 Corporation for Digital Scholarship
					Vienna, Virginia, USA
					https://www.zotero.org

	This file is part of Zotero.

	Zotero is free software: you can redistribute it and/or modify
	it under the terms of the GNU Affero General Public License as published by
	the Free Software Foundation, either version 3 of the License, or
	(at your option) any later version.

	Zotero is distributed in the hope that it will be useful,
	but WITHOUT ANY WARRANTY; without even the implied warranty of
	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
	GNU Affero General Public License for more details.

	You should have received a copy of the GNU Affero General Public License
	along with Zotero.  If not, see <http://www.gnu.org/licenses/>.

	***** END LICENSE BLOCK *****
*/

// Runs SingleFile on the page loaded in the share extension's snapshot web view.
// Expects single-file-hooks-frames.js, single-file-bootstrap.js and single-file.js to be injected first.

(function () {
	// Same options as desktop Zotero and the Zotero Connector (zotero/zotero chrome/content/zotero/xpcom/singlefile.js),
	// limited to the ones `getPageData` reads.
	const CONFIG = {
		removeHiddenElements: true,
		removeUnusedStyles: true,
		removeUnusedFonts: true,
		removeFrames: true,
		removeImports: true,
		blockScripts: true,
		blockVideos: true,
		blockAudios: true,
		compressHTML: true,
		compressCSS: false,
		loadDeferredImages: true,
		loadDeferredImagesMaxIdleTime: 1500,
		loadDeferredImagesBlockCookies: false,
		loadDeferredImagesBlockStorage: false,
		loadDeferredImagesKeepZoomLevel: false,
		loadDeferredImagesNativeTimeout: true,
		shadowEnabled: true,
		maxResourceSizeEnabled: false,
		maxResourceSize: 10,
		removeAlternativeFonts: true,
		removeAlternativeMedias: true,
		removeAlternativeImages: true,
		groupDuplicateImages: true,
		saveRawPage: false,
		resolveFragmentIdentifierURLs: false,
		saveFavicon: true,
		includeBOM: false,
		includeInfobar: false,
		insertMetaNoIndex: false,
		insertMetaCSP: true,
		passReferrerOnError: false,
		insertSingleFileComment: true,
		blockMixedContent: false
	};

	// iOS differences, set by the native side before capture (see `ZoteroSnapshot.capture`).
	// - The page's own scripts don't run in the snapshot web view, so nothing reacts to SingleFile scrolling to trigger
	//   lazy loading. Skipping it saves `loadDeferredImagesMaxIdleTime`.
	// - Share extensions have a tight memory limit and every resource passes through it, so a per-resource size cap is on.
	const IOS_OVERRIDES = {
		loadDeferredImages: false,
		maxResourceSizeEnabled: true
	};

	// SingleFile can start dozens of requests at once. Each one goes through native code, so limit how many run together.
	const MAX_CONCURRENT_FETCHES = 12;
	let activeFetches = 0;
	const waitingFetches = [];

	async function throttled(task) {
		if (activeFetches >= MAX_CONCURRENT_FETCHES) {
			await new Promise(resolve => waitingFetches.push(resolve));
		}
		activeFetches++;
		try {
			return await task();
		}
		finally {
			activeFetches--;
			const next = waitingFetches.shift();
			if (next) {
				next();
			}
		}
	}

	function base64ToArrayBuffer(base64) {
		const binary = atob(base64);
		const bytes = new Uint8Array(binary.length);
		for (let i = 0; i < binary.length; i++) {
			bytes[i] = binary.charCodeAt(i);
		}
		return bytes.buffer;
	}

	let stats = { requests: 0, failures: 0, bytes: 0 };

	// Resources are fetched by native code with the shared page's cookies, so cross-origin images, styles and fonts
	// aren't blocked by CORS (the Connector falls back to a background-page request for the same reason).
	async function nativeFetch(url, options = {}) {
		stats.requests++;
		let reply;
		try {
			reply = await throttled(() => window.webkit.messageHandlers.singleFileFetchHandler.postMessage({
				url: String(url),
				referrer: options.referrer || null
			}));
		}
		catch (e) {
			stats.failures++;
			throw e;
		}
		const headers = new Map();
		for (const [name, value] of Object.entries(reply.headers || {})) {
			headers.set(name.toLowerCase(), value);
		}
		const buffer = base64ToArrayBuffer(reply.body || "");
		stats.bytes += buffer.byteLength;
		return {
			status: reply.status,
			headers: { get: name => headers.get(String(name).toLowerCase()) ?? null },
			arrayBuffer: async () => buffer
		};
	}

	window.ZoteroSnapshot = {
		capture: async function (useIOSOverrides) {
			stats = { requests: 0, failures: 0, bytes: 0 };
			const config = Object.assign({}, CONFIG, useIOSOverrides ? IOS_OVERRIDES : {});
			const layoutWidth = document.documentElement.clientWidth;
			const pageData = await singlefile.getPageData(config, { fetch: nativeFetch, frameFetch: nativeFetch });
			return { content: pageData.content, title: pageData.title || document.title, stats, layoutWidth };
		}
	};
})();

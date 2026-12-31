var ExtensionScriptClass = function() {};

// Returns the page's HTML for a webpage snapshot, as a whole document.
// - The doctype and the `<html>` element's attributes are kept: without the doctype the snapshot would render in quirks mode,
//   where layouts that rely on percentage heights break.
// - Rules that page scripts add with `CSSStyleSheet.insertRule` (CSS-in-JS libraries do this) exist only in the CSSOM, so
//   `innerHTML` loses them and the snapshot would be unstyled. They're written into their `<style>` elements.
function serializeForSnapshot() {
    var doctype = document.doctype ? new XMLSerializer().serializeToString(document.doctype) + '\n' : '';
    var styles = document.querySelectorAll('style');
    var replacements = {};
    var hasReplacements = false;
    for (var i = 0; i < styles.length; i++) {
        var rules;
        try {
            rules = styles[i].sheet && styles[i].sheet.cssRules;
        }
        catch (e) {}
        if (!rules || !rules.length) continue;
        var textRuleCount = 0;
        var text = styles[i].textContent;
        if (text.trim().length) {
            try {
                var parsed = new CSSStyleSheet();
                parsed.replaceSync(text);
                textRuleCount = parsed.cssRules.length;
            }
            catch (e) {
                continue;
            }
        }
        if (rules.length > textRuleCount) {
            replacements[i] = Array.prototype.map.call(rules, function (rule) { return rule.cssText; }).join('\n');
            hasReplacements = true;
        }
    }
    var adopted = [];
    try {
        (document.adoptedStyleSheets || []).forEach(function (sheet) {
            Array.prototype.forEach.call(sheet.cssRules, function (rule) { adopted.push(rule.cssText); });
        });
    }
    catch (e) {}
    if (!hasReplacements && !adopted.length) {
        return doctype + document.documentElement.outerHTML;
    }
    var clone = document.documentElement.cloneNode(true);
    var cloneStyles = clone.querySelectorAll('style');
    for (var index in replacements) {
        if (cloneStyles[index]) cloneStyles[index].textContent = replacements[index];
    }
    if (adopted.length) {
        var style = document.createElement('style');
        style.textContent = adopted.join('\n');
        (clone.querySelector('head') || clone).appendChild(style);
    }
    return doctype + clone.outerHTML;
}

// Returns the size of the page's layout viewport in CSS pixels, so that the snapshot can be laid out at the same size: SingleFile
// removes elements that are hidden, and media queries decide which ones are. The layout viewport doesn't change with pinch zoom,
// unlike `window.innerWidth`.
function viewportForSnapshot() {
    var element = document.compatMode === 'BackCompat' ? document.body : document.documentElement;
    if (!element) return null;
    return { "width": element.clientWidth, "height": element.clientHeight };
}

ExtensionScriptClass.prototype = {
    run: function(arguments) {
        var cookies = "";
        try {
            cookies = document.cookie;
        } catch (e) {}

        if (!document) {
            arguments.completionFunction({"hasDocument": false,
                                          "cookies": cookies,
                                          "userAgent": window.navigator.userAgent});
            return;
        }
        if (!document.documentElement) {
            arguments.completionFunction({"hasDocument": true,
                                          "title": document.title,
                                          "url": document.URL,
                                          "contentType": document.contentType,
                                          "cookies": cookies,
                                          "userAgent": window.navigator.userAgent,
                                          "referrer": document.referrer});
            return;
        }

        let allFrames = document.querySelectorAll('iframe, frame');
        var frames = [];

        for (var idx = 0; idx < allFrames.length; idx++) {
        	let frame = allFrames[idx];
            let url = new URL(frame.src, document.location.href);

            // Don't bother trying if domain is different
            if (url.host != document.location.host) {
                frames.push("");
                continue;
            }

            // This might fail for other reasons ('sandbox' attribute?)
            try {
                frames.push(frame.contentWindow.document.documentElement.innerHTML);
            }
            catch (e) {
                frames.push("");
            }
        }

        var snapshotHtml = null;
        try {
            snapshotHtml = serializeForSnapshot();
        }
        catch (e) {}

        var snapshotViewport = null;
        try {
            snapshotViewport = viewportForSnapshot();
        }
        catch (e) {}

      	arguments.completionFunction({"hasDocument": true,
                                      "snapshotHtml": snapshotHtml,
                                      "snapshotViewport": snapshotViewport,
                                      "title": document.title,
                             	      "url": document.URL,
                                      "contentType": document.contentType,
                                      "html": document.documentElement.innerHTML,
                                      "cookies": cookies,
                                      "frames": frames,
                                      "userAgent": window.navigator.userAgent,
                                      "referrer": document.referrer});
    }
};

// The JavaScript file must contain a global object named "ExtensionPreprocessingJS".
var ExtensionPreprocessingJS = new ExtensionScriptClass;

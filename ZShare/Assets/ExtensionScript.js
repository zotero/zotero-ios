var ExtensionScriptClass = function() {};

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

        var result = {"hasDocument": true,
                      "title": document.title,
                      "url": document.URL,
                      "contentType": document.contentType,
                      "html": document.documentElement.innerHTML,
                      "cookies": cookies,
                      "frames": frames,
                      "userAgent": window.navigator.userAgent,
                      "referrer": document.referrer};

        if (document.head && document.body) {
            let shell = document.documentElement.cloneNode(false);
            shell.append(document.head.cloneNode(false), document.body.cloneNode(false));
            result["html"] = shell.outerHTML;
            let head = "";
            let body = "";
            let afterBody = false;
            for (let child of document.documentElement.children) {
                if (child === document.head) {
                    head += child.innerHTML;
                } else if (child === document.body) {
                    body += child.innerHTML;
                    afterBody = true;
                } else if (afterBody) {
                    body += child.outerHTML;
                } else {
                    head += child.outerHTML;
                }
            }
            result["head"] = head;
            result["body"] = body;
        }

        arguments.completionFunction(result);
    }
};

// The JavaScript file must contain a global object named "ExtensionPreprocessingJS".
var ExtensionPreprocessingJS = new ExtensionScriptClass;

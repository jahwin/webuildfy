import Foundation

enum WorkspacePreviewDownloadBridgeScript {
    static let handlerName = "webuildfyPreviewDownload"

    /// Intercepts JS save flows that use `blob:` / `data:` URLs (Figma export, etc.).
    static let source = #"""
    (function () {
      if (window.__webuildfyPreviewDownloadInstalled) return;
      Object.defineProperty(window, "__webuildfyPreviewDownloadInstalled", { value: true });

      var HANDLER = "webuildfyPreviewDownload";
      var MAX_BRIDGE_BYTES = 48 * 1024 * 1024;

      function post(payload) {
        try {
          window.webkit.messageHandlers[HANDLER].postMessage(payload);
        } catch (error) {}
      }

      function suggestedFilename(anchor) {
        var name = anchor.getAttribute("download");
        if (name && String(name).trim()) return String(name).trim();
        try {
          var href = anchor.href || "";
          if (href.indexOf("blob:") === 0 || href.indexOf("data:") === 0) {
            return "download";
          }
          var url = new URL(href);
          var last = url.pathname.split("/").pop();
          if (last) return last;
        } catch (error) {}
        return "download";
      }

      function isBlobOrDataHref(href) {
        if (!href) return false;
        return href.indexOf("blob:") === 0 || href.indexOf("data:") === 0;
      }

      var originalAnchorClick = HTMLAnchorElement.prototype.click;

      function deliverFromAnchor(anchor) {
        var href = anchor.href || "";
        if (!anchor.hasAttribute("download") || !isBlobOrDataHref(href)) return false;

        fetch(href)
          .then(function (response) { return response.blob(); })
          .then(function (blob) {
            if (blob.size > MAX_BRIDGE_BYTES) {
              originalAnchorClick.call(anchor);
              return;
            }
            var reader = new FileReader();
            reader.onload = function () {
              var result = String(reader.result || "");
              var comma = result.indexOf(",");
              var base64 = comma >= 0 ? result.slice(comma + 1) : result;
              post({
                filename: suggestedFilename(anchor),
                base64: base64,
                mimeType: blob.type || ""
              });
            };
            reader.readAsDataURL(blob);
          })
          .catch(function () {
            originalAnchorClick.call(anchor);
          });

        return true;
      }

      document.addEventListener(
        "click",
        function (event) {
          var target = event.target;
          var anchor = target && target.closest ? target.closest("a[download]") : null;
          if (!anchor) return;
          var href = anchor.href || "";
          if (!isBlobOrDataHref(href)) return;
          event.preventDefault();
          event.stopImmediatePropagation();
          deliverFromAnchor(anchor);
        },
        true
      );

      HTMLAnchorElement.prototype.click = function () {
        if (this.hasAttribute("download")) {
          var href = this.href || "";
          if (isBlobOrDataHref(href) && deliverFromAnchor(this)) {
            return;
          }
        }
        return originalAnchorClick.call(this);
      };
    })();
    """#
}

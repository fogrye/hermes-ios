// Run by Safari before the share sheet opens (NSExtensionJavaScriptPreprocessingFile): the page's address and title and
// the text selected on it, which the share itself does not carry. Anything that goes wrong leaves the plain share.
var ExtensionPreprocessingJS = {
    run: function (arguments) {
        var selection = "";
        try {
            selection = String(window.getSelection() || "").slice(0, 4000);
        } catch (error) {}
        arguments.completionFunction({
            url: document.URL,
            title: document.title || "",
            selection: selection
        });
    },
    finalize: function (arguments) {}
};

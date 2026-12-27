// SPDX-License-Identifier: GPL-3.0-or-later

/// Adjustments to the iCloud sign-in page shown in the app's window.
public enum SignInPage {
    /// Leaves "Sign in with passkey" out of Apple's sign-in form. macOS lets only
    /// approved web browsers use another site's passkeys, so here the button can
    /// only fail. This turns off the option in the settings the www.icloud.com
    /// page passes to Apple's form; nothing runs in the form itself, where the
    /// password is typed. If Apple renames the option, the button just comes back.
    public static let hidePasskeyScript = """
        document.addEventListener("load", () => {
          // Runs as Apple's form script finishes loading, before the page uses it.
          const auth = window.AppleID?.service?.auth;
          if (typeof auth?.init !== "function" || auth.init.withoutPasskey) return;
          const original = auth.init;
          auth.init = function (options) {
            if (options?.features) options.features.enableSwpAuth = false;
            return original.apply(this, arguments);
          };
          auth.init.withoutPasskey = true;
        }, true);
        """
}

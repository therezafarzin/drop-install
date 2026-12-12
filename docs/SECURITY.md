# Security model

All imported content is untrusted.

* **Archives**: entry names are listed with `unzip -Z1` / `tar -tf` and rejected if absolute, `~`-prefixed, drive-lettered,
  containing NUL or any `..` component — *before* extraction. After extraction the tree is walked again; relative symlinks
  that leave the workspace are critical, absolute symlinks are warnings. On any critical finding the extraction is deleted.
  Extraction only ever targets a private `0700` temp directory.
* **Processes**: executables are launched with argument arrays (no shell interpolation), stdin closed, a minimal
  environment (secrets in the parent environment are not inherited), a timeout, and cancellation.
* **Scripts**: statically reviewed (sudo, remote-code piping, recursive deletes, Gatekeeper/SIP changes, shell-profile
  edits, network, system config, obfuscation). Execution requires explicit approval **bound to the SHA-256 of the reviewed
  content**; modified scripts are refused. High-risk findings need a second acknowledgement; network use needs its own.
  Static review is a screening aid, not a sandbox — it can miss obfuscated behaviour.
* **Never done**: sudo, disabling Gatekeeper/SIP, removing quarantine, editing shell config, force-quitting apps,
  auto-agreeing to DMG licences, installing dependencies, replacing an app without confirmation.
* **Destinations**: only `/Applications` or inside the home folder; system paths refused. `~/Applications` is default.
* **PKG**: opened in the native Installer (which handles authorization and Gatekeeper). Success is only reported after a
  new package receipt is observed.
* **Reports** redact tokens, passwords, API keys, AWS keys, private keys, and the home path.
* **Removal** only applies to apps recorded in the library, requires confirmation, uses the Trash, and checks the bundle ID.

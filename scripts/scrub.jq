# Turns a raw n8n workflow export into a copy that is safe to publish.
# Replaces private values by PATH, so this file holds no real values.
# Nodes are matched by TYPE, so a new Sheets or email node is scrubbed too.

# Accept both the editor's "Download" (one object) and the CLI's
# `n8n export:workflow` (an array with one workflow).
(if type == "array" then .[0] else . end)

# Allowlist: keep only what an importer needs. Anything else n8n adds
# (sharing/owner info, static data, timestamps, ...) is dropped by default.
| { name, nodes, connections, settings, meta, pinData, tags, nodeGroups, active }

# Instance-specific values: meaningless on another n8n, noisy in diffs.
| del(.meta.instanceId, .settings.errorWorkflow)

# Imported copies start switched off; the importer publishes once credentials are set.
| .active = false

| .nodes |= map(
    # Credential IDs go; the names ("SMTP account", ...) stay so the importer knows what to attach.
    (if .credentials then .credentials |= map_values(del(.id)) else . end)

    # Google Sheets: the sheet ID, plus the cached name and URLs n8n stores next to it.
    | if .type == "n8n-nodes-base.googleSheets" then
        .parameters.documentId.value = "YOUR_SHEET_ID"
        | del(.parameters.documentId.cachedResultName,
              .parameters.documentId.cachedResultUrl,
              .parameters.sheetName.cachedResultUrl)

      # Email nodes: sender and recipient.
      elif .type == "n8n-nodes-base.emailSend" then
        .parameters.fromEmail = "you@example.com"
        | .parameters.toEmail = "you@example.com"

      else . end
  )

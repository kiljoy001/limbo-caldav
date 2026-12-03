# Resume-site contact form contract

The public form posts to `POST /leads` on the CalDAV front end.  It is
the only public write path; the `leads` collection itself is not
granted to anonymous DAV clients.

## Form

Use `application/x-www-form-urlencoded` (the browser default) and a
timestamp generated when the form is rendered:

```html
<form action="https://calendar.example/leads" method="post" accept-charset="utf-8">
  <label>Name
    <input name="name" required maxlength="200" autocomplete="name">
  </label>

  <label>Email
    <input name="email" type="email" required maxlength="320"
           autocomplete="email">
  </label>

  <label>Message
    <textarea name="message" required maxlength="8192"></textarea>
  </label>

  <!-- Honeypot: hidden from people, not from naive bots. -->
  <div aria-hidden="true"
       style="position:absolute; left:-10000px; top:auto; width:1px;
              height:1px; overflow:hidden;">
    <label>Website
      <input name="website" tabindex="-1" autocomplete="off">
    </label>
  </div>

  <input type="hidden" name="ts" id="lead-ts">
  <button type="submit">Send</button>
</form>

<script>
  document.getElementById("lead-ts").value = Date.now();
</script>
```

`ts` is milliseconds since the epoch.  The endpoint rejects a
submission younger than 2 seconds (usually a bot) or older than one
hour (a stale cached page); regenerating it on page load is enough.

## Response

`POST /leads` returns JSON:

| status | body |
|---|---|
| 201 | `{"ok":true,"uid":"lead-..."}` |
| 202 | `{"ok":true}` — honeypot filled, nothing stored |
| 400 | `{"ok":false,"error":"..."}` |
| 413 | message over the configured `maxbody` |
| 415 | not `application/x-www-form-urlencoded` |
| 429 | over the per-source submission rate |
| 405 | not POST |

The page may simply show “Thanks” on 2xx and a generic error
otherwise; the detailed `error` text is for logging, not for display.

## Operational notes

- Serve the form and `/leads` over HTTPS.  The endpoint has no
  authentication and no CSRF token; HTTPS protects the message in
  transit and the rate limit bounds abuse.
- The source used for rate limiting is the HTTP peer address.  Behind a
  reverse proxy, forward the client address or the proxy becomes the
  single source.
- Required fields and limits are controlled by `leads.config`
  (`maxbody`, `ratewindow`, `ratemax`); the form's `maxlength` values
  are only a client-side courtesy.

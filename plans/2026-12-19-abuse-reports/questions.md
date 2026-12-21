# Questions

- Q1. Login over plain HTTP, as on an onion address.
  - The session cookie is `Secure`, so browsers keep it only over HTTPS and on 127.0.0.1.
  - Keep `Secure` (recommended): `/admin` is used over HTTPS.
  - Drop `Secure` on plain HTTP ports.
- Q2. Reset of the daily block quota.
  - The count of blocks is reset only by the stats logging thread; with stats logging off, the quota is never reset.
  - Reset at midnight UTC in its own thread (recommended).
  - Keep the reset in the stats thread.

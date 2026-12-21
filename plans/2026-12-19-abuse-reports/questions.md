# Questions

- Q2. Reset of the daily block quota.
  - The count of blocks is reset only by the stats logging thread; with stats logging off, the quota is never reset.
  - Reset at midnight UTC in its own thread (recommended).
  - Keep the reset in the stats thread.
- Q3. Answer to `/admin` with a wrong or missing page token, and without `admin_password`.
  - The same 404 as for an address that does not exist (recommended).
  - A redirect to `/`.
- Q5. The list of a link that nobody reported, after the operator adds it.
  - In review (recommended): the operator has already seen it.
  - New: with the links that nobody has looked at.

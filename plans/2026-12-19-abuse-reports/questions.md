# Questions

- Q2. Reset of the daily block quota.
  - The count of blocks is reset only by the stats logging thread; with stats logging off, the quota is never reset.
  - Reset at midnight UTC in its own thread (recommended).
  - Keep the reset in the stats thread.

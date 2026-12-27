# Questions

- Q1. The Docker image runs `smp-server init --yes` at its first start (scripts/docker/entrypoint-smp-server). With D5, it needs the choice too. Options:
  - the variable `REPORTS=on` or `REPORTS=off` is required at the first start, and the container exits with an error without it, as without `ADDR`; a container set up earlier starts without it; the compose files and README pass `REPORTS`;
  - the image passes `on` itself: Docker setups keep working unchanged, and the choice of D5 is not asked there.
  Recommendation: the required variable, as D5 states for setup by a script. Built as recommended.
- Q2. Names, built as proposed in the conversation: the setting `accept_reports` in `[WEB]`, the option `--accept-reports on|off`, the control port commands `reports on` and `reports off`, and the texts of the product surface in part 1. Recommendation: these names.
- Q3. With reports off, link pages hide the report link (part 1, R6), and `/admin` and the webhook calls of earlier reports are unchanged. Recommendation: as stated.
- Q4. The control port commands `reports on` and `reports off` are allowed with the user role, as `block` and `unblock`; the other option is the admin role only. Recommendation: the user role, as for blocks.

# Flyway squash validator

Checks that squashed Flyway migrations create the same PostgreSQL database as the
original ones.

1. Copy these files into a folder in your project, for example
   `tools/flyway-squash-validator`.
2. In that folder, copy `.env.example` to `.env` and fill in all values.
3. Run in that folder:

```sh
docker compose run --build --rm validator
```

`PASS` means the databases match. `FAIL` shows the differences.

[MIT License](LICENSE)

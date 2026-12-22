{-# LANGUAGE QuasiQuotes #-}

module Simplex.Messaging.Agent.Store.SQLite.Migrations.M20261222_e2e_v4 where

import Database.SQLite.Simple (Query)
import Database.SQLite.Simple.QQ (sql)

m20261222_e2e_v4 :: Query
m20261222_e2e_v4 =
  [sql|
ALTER TABLE ratchets ADD COLUMN e2e_offer BLOB;
ALTER TABLE ratchets ADD COLUMN rc_verify_code_transcript BLOB;
ALTER TABLE ratchets ADD COLUMN rc_peer_max_version INTEGER;
ALTER TABLE ratchets ADD COLUMN rc_refused INTEGER NOT NULL DEFAULT 0;

ALTER TABLE address_ratchet_keys ADD COLUMN conn_req BLOB;
ALTER TABLE address_ratchet_keys ADD COLUMN e2e_min_version INTEGER;
ALTER TABLE address_ratchet_keys ADD COLUMN e2e_max_version INTEGER;
ALTER TABLE address_ratchet_keys ADD COLUMN published_at TEXT;
  |]

down_m20261222_e2e_v4 :: Query
down_m20261222_e2e_v4 =
  [sql|
ALTER TABLE address_ratchet_keys DROP COLUMN published_at;
ALTER TABLE address_ratchet_keys DROP COLUMN e2e_max_version;
ALTER TABLE address_ratchet_keys DROP COLUMN e2e_min_version;
ALTER TABLE address_ratchet_keys DROP COLUMN conn_req;

ALTER TABLE ratchets DROP COLUMN rc_refused;
ALTER TABLE ratchets DROP COLUMN rc_peer_max_version;
ALTER TABLE ratchets DROP COLUMN rc_verify_code_transcript;
ALTER TABLE ratchets DROP COLUMN e2e_offer;
  |]

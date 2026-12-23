{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE QuasiQuotes #-}

module Simplex.Messaging.Agent.Store.Postgres.Migrations.M20261222_e2e_v4 where

import Data.Text (Text)
import Text.RawString.QQ (r)

m20261222_e2e_v4 :: Text
m20261222_e2e_v4 =
  [r|
ALTER TABLE ratchets ADD COLUMN e2e_offer BYTEA;
ALTER TABLE ratchets ADD COLUMN rc_verify_code_transcript BYTEA;
ALTER TABLE ratchets ADD COLUMN rc_peer_max_version INTEGER;
ALTER TABLE ratchets ADD COLUMN rc_refused SMALLINT NOT NULL DEFAULT 0;

ALTER TABLE address_ratchet_keys ADD COLUMN conn_req BYTEA;
ALTER TABLE address_ratchet_keys ADD COLUMN e2e_min_version INTEGER;
ALTER TABLE address_ratchet_keys ADD COLUMN e2e_max_version INTEGER;
ALTER TABLE address_ratchet_keys ADD COLUMN published_at TIMESTAMPTZ;
|]

down_m20261222_e2e_v4 :: Text
down_m20261222_e2e_v4 =
  [r|
ALTER TABLE address_ratchet_keys DROP COLUMN published_at;
ALTER TABLE address_ratchet_keys DROP COLUMN e2e_max_version;
ALTER TABLE address_ratchet_keys DROP COLUMN e2e_min_version;
ALTER TABLE address_ratchet_keys DROP COLUMN conn_req;

ALTER TABLE ratchets DROP COLUMN rc_refused;
ALTER TABLE ratchets DROP COLUMN rc_peer_max_version;
ALTER TABLE ratchets DROP COLUMN rc_verify_code_transcript;
ALTER TABLE ratchets DROP COLUMN e2e_offer;
|]

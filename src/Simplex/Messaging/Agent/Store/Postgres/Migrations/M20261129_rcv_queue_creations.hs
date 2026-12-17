{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE QuasiQuotes #-}

module Simplex.Messaging.Agent.Store.Postgres.Migrations.M20261129_rcv_queue_creations where

import Data.Text (Text)
import Text.RawString.QQ (r)

m20261129_rcv_queue_creations :: Text
m20261129_rcv_queue_creations =
  [r|
CREATE TABLE rcv_queue_creations(
  rcv_queue_creation_id BIGINT PRIMARY KEY GENERATED ALWAYS AS IDENTITY,
  host TEXT NOT NULL,
  port TEXT NOT NULL,
  rcv_public_key BYTEA NOT NULL,
  rcv_private_key BYTEA NOT NULL,
  created_at TIMESTAMPTZ NOT NULL
);

CREATE UNIQUE INDEX idx_rcv_queue_creations_rcv_public_key ON rcv_queue_creations(host, port, rcv_public_key);
CREATE INDEX idx_rcv_queue_creations_created_at ON rcv_queue_creations(created_at);
|]

down_m20261129_rcv_queue_creations :: Text
down_m20261129_rcv_queue_creations =
  [r|
DROP INDEX idx_rcv_queue_creations_created_at;
DROP INDEX idx_rcv_queue_creations_rcv_public_key;
DROP TABLE rcv_queue_creations;
|]

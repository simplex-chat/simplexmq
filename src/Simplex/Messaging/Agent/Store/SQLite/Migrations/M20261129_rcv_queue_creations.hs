{-# LANGUAGE QuasiQuotes #-}

module Simplex.Messaging.Agent.Store.SQLite.Migrations.M20261129_rcv_queue_creations where

import Database.SQLite.Simple (Query)
import Database.SQLite.Simple.QQ (sql)

m20261129_rcv_queue_creations :: Query
m20261129_rcv_queue_creations =
  [sql|
CREATE TABLE rcv_queue_creations(
  rcv_queue_creation_id INTEGER PRIMARY KEY AUTOINCREMENT,
  host TEXT NOT NULL,
  port TEXT NOT NULL,
  rcv_public_key BLOB NOT NULL,
  rcv_private_key BLOB NOT NULL,
  created_at TEXT NOT NULL
) STRICT;

CREATE UNIQUE INDEX idx_rcv_queue_creations_rcv_public_key ON rcv_queue_creations(host, port, rcv_public_key);
CREATE INDEX idx_rcv_queue_creations_created_at ON rcv_queue_creations(created_at);
|]

down_m20261129_rcv_queue_creations :: Query
down_m20261129_rcv_queue_creations =
  [sql|
DROP INDEX idx_rcv_queue_creations_created_at;
DROP INDEX idx_rcv_queue_creations_rcv_public_key;
DROP TABLE rcv_queue_creations;
|]

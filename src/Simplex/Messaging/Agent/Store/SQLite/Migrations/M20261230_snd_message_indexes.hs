{-# LANGUAGE QuasiQuotes #-}

module Simplex.Messaging.Agent.Store.SQLite.Migrations.M20261230_receipt_lookup_index where

import Database.SQLite.Simple (Query)
import Database.SQLite.Simple.QQ (sql)

m20261230_receipt_lookup_index :: Query
m20261230_receipt_lookup_index =
  [sql|
DROP INDEX idx_snd_messages_rcpt_internal_id;
CREATE INDEX idx_snd_messages_rcpt_internal_id ON snd_messages(conn_id, rcpt_internal_id, internal_id, rcpt_status)
WHERE rcpt_internal_id IS NOT NULL;
  |]

down_m20261230_receipt_lookup_index :: Query
down_m20261230_receipt_lookup_index =
  [sql|
DROP INDEX idx_snd_messages_rcpt_internal_id;
CREATE INDEX idx_snd_messages_rcpt_internal_id ON snd_messages(conn_id, rcpt_internal_id);
  |]

{-# LANGUAGE QuasiQuotes #-}

module Simplex.Messaging.Agent.Store.SQLite.Migrations.M20261230_snd_message_indexes where

import Database.SQLite.Simple (Query)
import Database.SQLite.Simple.QQ (sql)

m20261230_snd_message_indexes :: Query
m20261230_snd_message_indexes =
  [sql|
DROP INDEX idx_snd_messages_rcpt_internal_id;
CREATE INDEX idx_snd_messages_rcpt_internal_id ON snd_messages(conn_id, rcpt_internal_id, internal_id, rcpt_status)
WHERE rcpt_internal_id IS NOT NULL;

DROP INDEX idx_snd_messages_conn_id_internal_id;
CREATE UNIQUE INDEX idx_snd_messages_conn_id_internal_id ON snd_messages(conn_id, internal_id);
  |]

down_m20261230_snd_message_indexes :: Query
down_m20261230_snd_message_indexes =
  [sql|
DROP INDEX idx_snd_messages_conn_id_internal_id;
CREATE INDEX idx_snd_messages_conn_id_internal_id ON snd_messages(conn_id, internal_id);

DROP INDEX idx_snd_messages_rcpt_internal_id;
CREATE INDEX idx_snd_messages_rcpt_internal_id ON snd_messages(conn_id, rcpt_internal_id);
  |]

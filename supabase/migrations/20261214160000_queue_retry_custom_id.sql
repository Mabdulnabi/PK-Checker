-- Each send from the queue uses a new id at TurniScan (order id + "-r" + try number), because a
-- retry with the same id kept being refused while a new order with the same file was accepted.
-- queue_tries counts the queue sends of an order; turnitin-webhook strips the "-rN" part.
alter table public.orders add column if not exists queue_tries integer not null default 0;

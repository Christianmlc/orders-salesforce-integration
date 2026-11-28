# Order Status: Salesforce integration

Orders (external) sends signed status events to an Apex REST endpoint. Salesforce keeps an
order summary under each Account and reads line-level detail live.

## Design at a glance

```
Orders --signed POST--> OrderEventRestResource     authenticate, parse, map to HTTP status
                          └─ OrderEventService     one transaction: log event, upsert Account and order
                               └─ OrderEnrichmentJob (async) --GET--> Orders API  amount, account name
Order record page: orderLines (LWC) -> OrderLinesController --GET--> Orders API   lines, participant
```

| Class | Responsibility |
|---|---|
| `OrderEventRestResource` | HTTP only |
| `WebhookSignatureVerifier` | HMAC-SHA256 over the raw bytes, constant-time comparison |
| `OrderEvent` | Payload parsing and validation |
| `OrderEventIntake` | One outcome per received event, single or batched |
| `OrderStatus` | Lifecycle ordering rule |
| `OrderEventService` | Idempotency, ordering, persistence |
| `OrdersApiClient` | Callouts and API error classification |
| `OrderEnrichmentJob` | Fetches missing data, backs off, records failures |
| `OrderLinesController` | Live read for the UI |
| `ApexLogger` | Best-effort writes to `Apex_Log__c` |

## What is stored and what is read live

| Data | Where | Why |
|---|---|---|
| Account ID, friendly ID, name, status | `Account` (custom external ID) | Users start from the Account |
| Order ID, number, status, status time, amount | `External_Order__c` (master-detail to Account) | Related list, reports and automation need it locally |
| Event ID, type, time, outcome | `Order_Event__c` | Duplicate detection and audit trail |
| Lines, participant reference | Not stored; live | Not in events, only needed when someone opens one order, and avoids holding stale copies and participant data |

The request was "all of the order data in Salesforce". I recommend this split instead:
copying every line costs a callout per event against a 60/minute limit, plus storage and
reconciliation, for data viewed one order at a time. The trade-off is that lines cannot be
reported on and are unavailable while Orders is down. See question 1.

A custom object is used instead of standard `Order`, which brings contract, price book and
activation rules that do not apply to a read-only mirror.

## Behaviour

**One event or many.** The spec defines one event per request, and that works unchanged
(`{"result": "applied"}`). Middleware such as an AWS queue consumer may group events, so the
endpoint also accepts a JSON array of up to 200 events and answers per item:
`{"results": [{"index": 0, "eventId": "evt_001", "orderId": "...", "result": "applied"}]}`.

- The signature covers the whole body, so whoever builds the batch must sign it with the
  shared secret. Per-event signatures from Orders do not carry over, and vendor envelopes
  (for example `{"Records": [...]}`) are not accepted.
- An invalid or unknown item is reported (`invalid`, `ignored`) and logged, and the rest are
  processed. A `200` therefore does not mean every item was accepted. Invalid items are not
  redelivered; their body is kept in `Apex_Log__c`.
- A failure while saving rolls back the whole batch and returns `500`. Redelivery is safe, but
  one record that always fails would block its batch.

**Idempotency.** `Order_Event__c.Event_Id__c` is unique, so the database rejects a repeat,
including concurrent ones. The log row and the order change commit together or not at all.

**Out-of-order delivery.** Statuses only move forward (`returned` is last), so an event is
applied only if its status ranks higher than the stored one. Timestamps are not used to decide.
Orders are locked (`FOR UPDATE`) while being updated. If two first events for one new record
race, one fails on the unique ID, returns 500 and succeeds on redelivery.

| Response | Meaning |
|---|---|
| `200` `applied` / `superseded` / `duplicate` | Safely recorded |
| `200` `ignored` | Authentic but unknown event type; retrying cannot help (only logged) |
| `400` | Signed but malformed payload (single event), bad JSON or empty batch |
| `413` | More than 200 events in one request |
| `401` | Missing or invalid signature |
| `500` | Nothing committed; redelivery is safe (includes a missing secret) |

**Enrichment** runs after commit, so an Orders outage never blocks or fails an event. It
handles 20 orders per run, honours `Retry-After` (rounded up to minutes, maximum 10), makes up
to 5 attempts, and writes the problem to `Sync Error`. It fetches once per record; if the API
reports a later status than we hold, it is applied.

**Logging.** Every request that reaches the endpoint writes one `Apex_Log__c` record (level,
result, HTTP status, event and order IDs). Failed enrichment attempts are logged too. Errors
keep the stack trace, and authentic requests that failed keep their body. Open the *Apex Logs*
tab to see them. Not logged: failures of the live lines component (a cacheable read cannot
write) and unhandled platform errors, which roll the log back with everything else.

**Bulk safety.** `OrderEventService.process` takes a list, with no SOQL or DML inside loops
over events (200 events in one request is covered by a test).

## Endpoint exposure

**Authenticated Apex REST** (`/services/apexrest/orders/events`). The sender needs an OAuth
token (a dedicated integration user with the `Orders Integration` permission set, using client
credentials flow) and every request must also carry a valid signature. This avoids any
anonymous surface and guest-user sharing and permission constraints, and callouts run as a
known user.

The catch: the spec shows the sender adding only a signature header. If Orders cannot obtain
a token, the alternative is a public Site. That needs a guest profile limited to this class and
a hand-off (for example a platform event) so processing runs as an integration user. See question 2.

## Setup

Prerequisites: a Developer Edition org and the Salesforce CLI, logged in
(`sf org login web --alias orders`).

```bash
sf project deploy start --source-dir force-app --target-org orders
sf org assign permset --name Orders_Integration --target-org orders
sf apex run --file scripts/apex/set-secret.apex --target-org orders
```

The deploy **replaces the standard `Account Layout`** with the retrieved copy that adds the
External Orders related list. Use a fresh org, or add the list by hand and remove that file.

Then:

1. **Account page.** Check that your Account page uses `Account Layout` and shows related lists.
2. **Orders API token.** Required for callouts. The mock accepts any non-empty value:

   ```bash
   scripts/set-token.sh orders
   ```

**Mock Orders API.** The spec's base URL is fictional, so the Named Credential `Orders_API`
points to static JSON in this repository (`mock/v1`), served by jsDelivr. It covers only the
sample account and its two orders; the data for `ord_52ab10` beyond the spec's list entry is
invented. It does not check the token, page results or return `429`. For the real service,
change the Named Credential URL and store its token.

The order record page with the live `orderLines` component is deployed and set as the
default for External Orders.

Without the token, statuses still update; `Amount` stays empty, the Account is named with its
friendly ID, `Sync Error` is filled, and the lines component shows an unavailable message.

## Security

| Concern | Control |
|---|---|
| Who may call the endpoint | Salesforce OAuth session, plus a valid HMAC signature |
| Webhook secret | Protected hierarchy custom setting, set after deploy. Administrators can read it |
| Outbound authentication | Named Credential + External Credential; the token is stored by Salesforce, not in source |
| Who may call Orders | Only users granted the credential principal by the permission set |
| Record access | Processing runs `without sharing`; the live lines read is enforced in user mode |

Not done: the OAuth client app and dedicated integration user for the sender are not part of
this repository (the simulation uses your CLI session), there is a single permission set with
write access where agents should be read-only, and the secret has no rotation. The webhook
secret shown here is the exercise fixture, not a real credential.

## Simulate events

Requires `openssl` and the CLI login above.

```bash
scripts/simulate.sh orders              # the five sample events, one request each
scripts/simulate.sh --batch orders      # the same five events in a single request
scripts/simulate.sh orders wrong-secret # every request is rejected with 401
```

Expected first run, in either mode: `applied`, `applied`, `duplicate`, `applied`, `applied`. Then open the
Account `AC-260914-017-2231`: `OR-261001-017-2231` is Sent and `OR-260922-017-1187` is Cleared.
To run it again from scratch:

```bash
sf apex run --file scripts/apex/reset-demo.apex --target-org orders
```

Tests (callouts mocked):

```bash
sf apex run test --class-names OrderEventRestResourceTest --code-coverage --result-format human --wait 10 --target-org orders
```

## Questions I would have asked

1. **Must lines and participant data live in Salesforce?** Is it for reporting, offline access
   or retention, and what are the privacy rules? *Assumed:* users need to see them, not report
   on them, so they are read live.
2. **Can Orders send an OAuth token?** *Assumed:* yes, in addition to the signature.
3. **How do we learn about new orders?** There is no `order.created` event. *Assumed:* an
   order may appear with its first status change. Otherwise we need that event or a scheduled sync.
4. **Do existing Salesforce Accounts correspond to Orders accounts?** *Assumed:* matching is by
   Orders account ID only; unmatched ones are created, and Orders owns their name.
5. **How do account renames and status changes reach us?** There are no account events.
   *Assumed:* fetching once is acceptable for now.
6. **Can an order's amount change?** *Assumed:* no, so it is fetched once.
7. **What volume and bursts should we expect, and can the rate limit be raised?** *Assumed:*
   low enough for one event per request and one background job per new order.
8. **Is forward-only status ordering guaranteed, including after `returned`?** *Assumed:* yes,
   `returned` is final. Corrections would need a sequence number from Orders.
9. **Is the signature enough against replay, and how is the secret rotated?** *Assumed:* event
   ID deduplication covers replay, and rotation can be added later.
10. **Who may see orders and amounts?** *Assumed:* anyone who can see the Account and has the
    permission set.
11. **How long must the event log and Apex logs be kept?** *Assumed:* indefinitely for this
    exercise.
12. **Will events arrive batched, for example through AWS or other middleware?** *Assumed:*
    Orders sends one per request, but a middleware may group them, so arrays of up to 200 are
    accepted. We would confirm who signs the batch, its maximum size, its envelope, and
    whether the sender reads per-item results.

13. **Should orders relate to an Opportunity, as in a CPQ quote-to-order flow, and carry
    products?** *Assumed:* no. Orders sends only an account ID, so orders hang from the Account.
    Linking to whichever Opportunity is open would be a guess: there may be none or several.
    With an originating opportunity or quote ID, I would move to standard `Order` and
    `OrderItem` under the Opportunity, mapping line types to products.

## Deliberately left out

- Opportunity, product and CPQ relationships, until Orders can identify the originating
  opportunity or quote (see question 13).
- Backfill and scheduled reconciliation from `GET /accounts/{id}/orders`, including recovery
  after a suspended subscription. This is the first thing I would add.
- Isolating a failing record inside a batch so the others still commit.
- Alerting on errors, and a replay button. Enrichment gives up after 5 attempts.
- Consolidating enrichment jobs to protect the rate limit under bursts.
- Purging old `Order_Event__c` and `Apex_Log__c` rows (Developer Edition storage is small).
  Successful requests are logged too, which a production setup would likely make configurable.
- Secret rotation with two active secrets, and encrypted storage. The secret is a protected
  custom setting, visible to administrators in an unmanaged org.
- Live display of line changes without a page refresh, and further UI work.

package main

const guide = `
REMEDIUM FOR LLM AGENTS

Remedium keeps a family's homeopathic remedies: what is in stock, who takes what, and when to remind them. It is an
inventory and reminder tool. Never give medical advice, and never choose a remedy, a dose or a course yourself: record
what the person decided.

START
  remedium status            who you act as, whether the token can write, what needs attention
  remedium scans unclear     tubes nobody could read yet: ask the person about them
  remedium help --json       every command with its flags
Output is JSON ({ "data", "meta" }) when stdout is not a terminal; errors are JSON on stderr. Branch on the exit code:
0 ok, 1 server or network, 2 usage or ambiguous name, 3 token, 4 not found, 5 conflict, 6 refused values,
7 rate limited or no LLM.

USE THE DIRECT COMMANDS
You are the language model: understand the request, then call the command it needs. "remedium ask" hands the sentence
to the app's own, smaller LLM; it is for callers without a model.

LOOK UP BEFORE YOU WRITE
  remedium remedies list belladonna       is it there, in which potency, how much is left
  remedium dictionary bell                the canonical spelling
  remedium members list                   the exact names
A REMEDY argument is an id or a name ("belladonna 30ch"). A name that fits several remedies is refused with their ids:
pick one, or ask the person. Lists are paged: --all fetches everything.

STOCK: THREE DIFFERENT THINGS
  A remedy not in the inventory yet:      remedies add NAME --potency P --scale S --total-granules N
  A new tube of a remedy you have:        remedies add-tube REMEDY [--granules N]     (capacity and stock grow)
  Granules spilled, lost or recounted:    remedies adjust REMEDY --type T --delta -N  (audited; capacity stays)
Do not change the stock with "remedies edit": it leaves no trace.

WHAT DEDUCTS STOCK
"rx add" takes the whole course (granules per dose x doses per day x days, for each member) at once. Recording a dose
("dose take", "reminders take") deducts nothing. "rx cancel" gives the unused granules back, "rx edit" reconciles.
So never adjust the stock for doses of a prescription.

A PHOTO OF A TRAY
You can probably see images: read the photo yourself.
  1. remedium scans upload tray.jpg --no-llm         note the scan id (a photo that is already there: start at 2)
  2. remedium scans image ID -o tray.jpg             the overview: count the tubes
  3. remedium scans image ID --region 0,0,0.5,0.5    zoom in for small labels, one part at a time, parts overlapping a
     little. X,Y,W,H are left, top, width, height as fractions of the photo; --rotate 90 (180, 270) turns the part.
  4. Write one entry per tube, only what you can read, with an honest confidence:
     [{"remedy_name":"Belladonna","potency":"30","scale":"CH","brand":"Boiron","confidence":0.9},
      {"remedy_name":"Vomica","unclear":true,"note":"blue cap, a sticker hides the potency"}]
  5. remedium scans add-items ID tubes.json          (or - to read stdin)
  6. remedium scans show ID                          check the names; "known": true is already in the inventory.
     Correct with scans edit-item (--unclear true --note TEXT when in doubt) and scans remove-item.
  7. remedium scans confirm ID --only-new            adds only what the inventory lacks
Confirming ADDS granules. "--all" also adds to known remedies: use it only for tubes really bought since, or a second
photo of the same tray doubles the stock.
Upload the original file: it keeps the detail. A photo sent through Telegram arrives reduced to about 1280 px, and
zooming cannot recover much. A tube cut off by the edge belongs to the neighbouring photo; if there is none, record it
as unclear.
Without a photo: scans import FILE. If you cannot see images: scans upload tray.jpg --wait uses the app's model.

TUBES YOU CANNOT READ
Never guess, and never leave one out silently: record it with "unclear": true and a "note" on what is visible and why
it cannot be read. Potency and scale may be missing; the name is what is readable, or "?". Unclear tubes are not added
to the stock, not even by confirming. Tell the person which ones they are and ask them to read the tube, then:
  remedium scans identify SCAN_ID ITEM_ID --potency 30 --scale CH        (add --remedy-name if the name was incomplete)
In a confirmed scan this adds the tube to the stock at once, also to a remedy you already have; otherwise the
confirmation adds it. If the tube was already counted, use scans remove-item instead.

RETRIES ARE SAFE
Every write that could act twice carries an idempotency key, and the program itself retries after a lost connection.
To repeat such a command across runs, give both runs the same --idempotency-key.

BEFORE YOU CHANGE OR DELETE
Confirm with the person what you are about to write when you had to interpret it. After a write, report what the
answer says, for example the stock that is left.
`

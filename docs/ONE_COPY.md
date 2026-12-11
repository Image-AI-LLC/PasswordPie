# One copy of each secret: technical design

Status: built, 2026-12-11, in four stages, each a pull request of its own ("Stages"): 1 (section 1, the switch), 2
(every database with its switch on: sections 2, 3, 4, 6 and 9), 3 (section 5, standing permissions by database) and 4
(sections 7 and 8, Move). [AGENTS.md](AGENTS.md) and [UX.md](UX.md) are the as-built references; this file is kept as
the record of why the pieces are the way they are. Where building found the design short, the sections below say so
under "As built".

Direct download only, like the rest of agent access, except the two merge rules ("In the core library"), which every
build carries.

## The rule

A secret is stored in one place. Sharing an item with agents is an authorization of that item where it is, not a copy
of it somewhere agents can reach. The owner and the agents read the same item, so a change is one edit.

## What breaks it today

Once an agents database is chosen (Preferences > Agents > Agents database), everything an agent reaches comes from
that one file: `agentSharedItems`, `agentSecret`, the sharing the pane and the details change, the standing
permissions, the waiting saves (`VaultSession+Agents.swift`). An item of another open database cannot be shared
(`canShareWithAgents`). A token the owner and an agent both use therefore has to exist twice, and a change to one copy
is not a change to the other. With a single database the rule already holds.

## The model

| | Today | With this design |
|---|---|---|
| Which databases serve agents | One: the agents database, a preference of this Mac | Every open database whose own switch **Agents may use this database** is on |
| Where that is decided | Preferences (`agentDatabasePath`) | In each database's custom data, under its master key |
| What can be shared | Items and folders of the agents database | Items and folders of every database whose switch is on |
| Where a reference is looked for | The agents database | The shared items of every open database whose switch is on |
| Standing permissions | In the agents database | In the database that holds the items; one approval over two databases makes one in each |
| A new item an agent saves | The agents database | The default database for agent saves (the same preference, with only this meaning left) |
| An item in the wrong database | Made again by hand in the other one | **Move to Another Database…**: one item, never two |

Two things do not change: agents see nothing until the owner shares it, and every use asks unless a standing
permission covers it.

What it costs: "a reference never reaches the personal database" becomes "a reference reaches only what is shared in a
database whose switch is on". An owner who wants the hard boundary keeps it by leaving the personal database's switch
off, which is the default.

## 1. The switch

**Where.** Custom data key `PasswordPie.AgentAccess`, JSON:

    {"version":1,"enabled":true,"at":1765400000}

`at` is when the owner last turned it, in seconds since 1970. No record means off. A record this version cannot read
means off, and is left as it is.

**Changing it.** Preferences > Agents lists every database of the list with its switch. It can be turned only while
that database is open; turning it writes the file. Turning it **off** also removes every standing permission the file
holds, of every Mac, in the same write: nothing in it is reachable any more, so nothing should be let through when it
is turned on again without the owner being asked. Turning it **on** from off does the same removal, for a standing
permission that reached the file while it was off (a copy merged in). What is shared stays ticked and does nothing
while the switch is off.

**On two Macs.** The switch travels with the file. Two copies are merged like a sharing record: the later `at` counts,
and at the same second, off (`AgentAccessRecord.merged`, in every build).

**The hint.** One preference, `agentEnabledHints`, maps each database path to whether the switch was on when this Mac
last had the database open. An entry is written each time a database opens and each time the switch is turned, and
removed when the database leaves the list; an entry for a path not in the list is dropped the next time the open
databases are published, so it never holds more than the list. It is read for one thing: whether a database that is not open is worth waiting for
("Waiting for an unlock"). It never makes a database serve agents: a hint that says on for a database whose switch is
off costs one request for an unlock and gives nothing.

**Default and migration.** Off, for a new database and for every database that never served agents. The databases that
serve agents today keep doing so:

- Migration runs once per Mac (preference `agentSwitchMigrated`), the first time the database that is the agents
  database today (`agentDatabasePath`: the one chosen, else the current one) is open in this version.
- Its switch is turned on when it has no record yet and agents were in use: agent access is on on this Mac, or the
  file holds anything shared, a standing permission or a waiting save. A Mac where agent access was never used gets no
  switch turned on, so a fresh install starts with every switch off.
- Every other open database that holds agent data of its own (something shared, a standing permission) and has no
  record gets an explicit off record in the same pass. That is the personal database of an owner who shared from it
  before choosing a separate agents database: its old ticks must not come back because a preference was rewritten.
- Until the migration has run, the path of today's agents database counts as hinted, so a request waits for it as it
  does today.

After the migration no preference can turn a switch, and any open database with no record that holds agent data of its
own (something shared, a standing permission or a waiting save) gets an explicit off record when it is open; one with
no record and nothing of agents in it is not written. Before it, the preference that names the agents database decides
which file gets its switch, exactly as it decides today which file serves agents.

## 2. Sharing

Sharing stays what it is (`PasswordPie.AgentSharing`: items by UUID, folders by path, in the file that holds them).
What changes is which files it counts in: every open database whose switch is on.

- **Share with Agents** in an item's details is offered for an item stored in such a database; not for a Chrome login,
  not for an item of a database whose switch is off.
- The pane's folder checkboxes and the list of items shared on their own are shown per database.
- Unsharing still ends, in the same write, the standing permissions of that file that name an item no longer shared.
- Nothing is ever written into a second database to make an item reachable. The only way an item gets into another
  database is the owner's **Move to Another Database…**.

## 3. References

`AgentVault.agentSharedItems()` returns the shared items of every database open to agents, each with its database's
path (`AgentItem.database`, which the broker never sends to an agent). `agentSecret` reads from that database, and only
while it is open, its switch is on and the item is still shared.

| Matches | Answer |
|---|---|
| One | The item |
| None | `not-available`, or a wait ("Waiting for an unlock") |
| More than one, each a different item | `ambiguous`, with their `pp://id/` references, as today; the matches may be in different databases |
| Two that have the same UUID, in two databases | `duplicate` (new, exit code 80) |

`duplicate` exists because the only stable reference to offer would be `pp://id/<UUID>`, which names both: `ambiguous`
would send the agent round in a circle. Its line tells the agent that trying again will not help and that the owner
has to remove one of the two or turn one database's switch off. It is answered for a `pp://id/` reference and for a
path whose matches include such a pair, and like every answer it is only ever about shared items. It is also the
backstop for every way two databases can end up holding one item (two copies of one file both in the list, a move
whose second write failed): nothing is handed out while it is unclear which copy is meant.

`list` shows the shared items of every database open to agents. `check` and `login` look among the same items.

As built, `duplicate` is answered for every match whose item UUID is shared in another database open to agents,
whichever field or reading matched, so a copy that lacks the field asked for does not make the other copy look like
the only one. `login --url` answers it when a candidate is such an item, and `check` counts such a name as `ambiguous`
(its own status for a name with more than one holder) rather than comparing one copy.

## 4. Waiting for an unlock

The session tells the broker two things: which databases are open to agents now (`agentOpenDatabases`), and whether a
database that may serve agents is closed (`agentLockedDatabases`: in the list, hinted, not open; while PasswordPie is
locked that is every hinted database).

- A request whose references are all found in the open databases never waits, whatever else is locked.
- A request with a reference that is not found waits, up to `--wait`, while a hinted database is closed, and looks
  again each time a database opens. When the wait ends with one still closed, the answer is `locked`; with none closed,
  `not-available`.
- `list`, `check`, and `status` wait only when no database is open to agents and a hinted one is closed. With one
  open they answer from what is open.
- A save that names no existing item waits in the same way before it is taken as a new item: the item may be in the
  database that is closed, and a second one must not be made beside it.
- PasswordPie locked and no database hinted: the answer is `locked` at once, with no lock screen raised. No database
  on this Mac is known to serve agents, so no agent gets to ask the owner for an unlock.

`agentVaultLocked` keeps its place in the protocol and means: nothing is open to agents, and PasswordPie is locked or a
hinted database is closed. `hello` and `status` report it.

While a request waits, the lock screen says who waits (PasswordPie locked), or Preferences > Agents opens with the
same line and the password field of each hinted database that did not open (PasswordPie unlocked).

A database open to agents that closes (PasswordPie locks, the database leaves the list, its switch is turned off)
withdraws every approval window: what was asked may have been in it. A request whose window was withdrawn answers
`locked` when an item it named is in a database that is no longer open, and `not-available` when that database is
open but its switch was turned off.

## 5. Standing permissions

A grant is kept in the database that holds the items it names, and names items of that database only. Nothing about
an item of one database is ever written into another: the agents database travels to Macs the personal one never
reaches.

- **Making one.** The approval window makes one decision. When the ticked rows are in two databases, the store writes
  one grant into each, each naming its own items, with the same agent, project, program, length and time. They are
  independent afterwards: revoking one leaves the other.
- **Covering a request.** Every secret asked for must be named by a grant in force in its own database, bound to this
  agent, project, program (or site, for a login), session and Mac. The grants that cover one request need not be one
  grant. A database that is closed has no grants in force, so its secrets are asked about again.
- **The window.** With rows from more than one database, each row says its database.
- **Preferences > Agents** lists the grants in force by database.
- **Revoke All** removes every grant, of every Mac, from every database that is open. It then says how many hinted
  databases are closed and were therefore not touched.
- Turning agent access off, an agent quitting, unsharing and turning a database's switch off end grants as described
  elsewhere, each in the file that holds them.

As built:

- Within one database, one grant still names every secret of the request that is in it; across databases, one grant
  per database. The answer's `by` and the activity line name the covering grant that ends soonest.
- If one of the two writes of an approval fails, the use still goes through, the other grant stays, and the next
  request with the failed database's secrets asks again. A write that adds a grant is refused when that database's
  switch is off at the moment of the write; a removal is not.
- Revoke All writes every open database, whatever its switch. What it did is said after the writes land, so it never
  claims a file it could not write. It counts for the databases open when it was chosen: a grant of a database that
  opens later is not revoked by it.
- Turning agent access off removes this Mac's session grants from every open database at once, and from each other
  database when it next opens.
- The window names each row's database as the pane names databases: the file name with its extension ("Personal.kdbx"),
  with a parent folder added when two files of the list share a name.
- No use is recorded per grant: there is no use count to keep in a file.

## 6. Saves

- A save that changes an existing shared item is kept, while it waits, in that item's database, and saving it is one
  write of that file. The proposal holds the item's place and a value for it, so it does not go into another database.
- A save that makes a new item is kept in, and written to, the **default database for agent saves**: the preference
  `agentDatabasePath`, narrowed to this meaning (the one chosen, else the current database). That database's switch
  must be on and it must be open; otherwise the save is refused (`not-available`) or waits as above. The new item is
  shared on its own unless its folder is shared, as today.
- The pane lists the waiting saves of every open database whose switch is on, and names the database of each when
  more than one is open to agents. The limit of 20 waiting saves is per file.
- As built: a proposal whose id is pending in two files (two copies of one file, both open to agents) is not saved
  from the list, since it is unclear which copy is meant; Reject rejects it in each.

## 7. Move to Another Database…

In an item's details, for an item stored in a KeePass database, while another one is open. The dialog:

- **Where**: the other open databases. The item keeps its folder path; folders are made as needed.
- **What goes**: **With its earlier versions**, or **The current version only**. The second leaves the item's history
  and its list of previous passwords behind, and they are deleted with the source item; the dialog says so. It is
  preselected when the destination is the default database for agent saves: earlier versions hold old passwords, and
  that database may be on a Mac nobody sits at.
- **What it means for agents**, in words: shared there or not (below), and that its standing permissions end.
- A line of advice: for an account you also use yourself, make a separate token for agents instead of moving the
  account's own password to a Mac nobody sits at.

What happens, in this order:

1. **The destination is written first.** The item arrives with the same UUID, its fields, attachments, tags and icon,
   and its history if chosen. Its place and modification times are now, so a deletion of the same item that another
   copy of the destination still lists does not remove it again.
2. Sharing: an item that was shared in the source (on its own or through a folder) is shared on its own in the
   destination, unless the folder it lands in is shared there already. When the destination's switch is off it
   arrives unshared, and the dialog said so. An item that was not shared and lands in a shared folder is shared by
   that folder, and the dialog said so.
3. **Only when the destination's file holds it, the source is written**: the item is deleted for good (not moved to
   the Recycle Bin, which would be a second copy), listed in the file's `DeletedObjects` as any KeePass app lists a
   deletion, and recorded as moved away (below). The standing permissions of the source that name it are removed and
   its own sharing record is marked unshared, in the same write.
4. If the second write fails, both files hold the item. Nothing is handed out for it meanwhile (`duplicate`), and
   choosing Move again finishes it: a destination that already holds the same item unchanged only has the source
   removed.

Standing permissions and waiting saves do not move. The agent asks once more; a save that was waiting for the item
says the item is no longer there and offers Reject, as it does today when an item goes away.

Refused: a destination that is a copy of the source (the same root group), a destination that already holds a
different version of the item, an item in the Recycle Bin, a Chrome login, a source or destination that is not a
KeePass database saved in place.

As built:

- **Attachments it cannot carry are refused.** An attachment is carried as a merge carries one: its bytes are copied
  into the destination's own list of binaries. A reference to bytes the file does not hold, or a file (source or
  destination) that also keeps KDBX 3 `Meta/Binaries`, which a reference could mean instead, refuses the move before
  anything is written (`attachmentsNotSupported`). An attachment held in an earlier version only moves with the
  current version only.
- **The bytes leave the source.** Attachment bytes that only the moved item (and its earlier versions) named are taken
  out of the source file with it, and the other items' references renumbered: one copy of a key file, not a second one
  nothing points at. Bytes another item names, in the Recycle Bin too, stay.
- **A record of moved items this version cannot read refuses the move** (`unreadableRecord`): the move could not be
  recorded, so the item could come back. The same holds for the destination's record (`unreadableRecordThere`): the
  item could not be noted as back there, and a version that reads the record would put it in the Recycle Bin.
- **`PreviousParentGroup` is not carried**: it names a group of the source's tree, which means nothing in the
  destination.
- The app checks everything a dry run of the first half can find before any file is written, so the owner sees a
  refusal in the window, not after one file changed. The second half is not tried again by itself: a failed second
  write is finished by choosing Move again.
- An item counts as shared in the source only while the source's switch is on: ticks in a database agents may not use
  do not become a share in the destination. A stale shared record for the item's UUID in the destination is marked
  unshared when the item was not shared, so the item arrives as the window said.
- A standing permission of the source that names the item is removed whole, as unsharing removes one, even when it also
  names other items of the source (section 5: one grant names every secret of a request in its database). Those items
  ask again. Nothing is written into the destination's grants.
- No Touch ID for a move, for the reason in decision 9.

## 8. A moved item does not come back

A deletion loses against a later change in KeePass merging, and in ours: an item changed on the other Mac after it was
deleted here stays. For a moved item that would bring a second live copy back into the source.

**The record.** Custom data key `PasswordPie.MovedAway` in the source:

    {"version":1,"items":[{"item":"<UUID>","at":1765400000,"away":true}]}

Two copies merge it item by item: the later `at` counts, and at the same second, away. Moving the item back into this
database writes `away: false` with the new time, so an older copy of the file cannot mark it away again.

**The rule**, at the end of every merge (`KDBXMerger`, so both builds keep it): an item the merged record marks away
that is in the merged database outside the Recycle Bin is moved into the Recycle Bin, and listed among the items
changed on both Macs (`MergeConflictLog`), with the time of the version that came back and the time of the move. The
place change is stamped with the later of those two times, not the clock, so two Macs that do the same merge write the
same file. A database without a Recycle Bin gets one from the merge, with a UUID derived from its root group's and the
same times, so two Macs that make it the same way make the same group, not two bins.

The owner sees "1 item was changed on both Macs"; the list says the item was moved to another database and that a
change made after that is in the Recycle Bin, with its fields' names under History as for any item. Carrying the
change over to the moved item is the owner's choice.

So two databases whose switches are on do not both hold one item outside the Recycle Bin through anything PasswordPie
does. Should it happen all the same (the owner restores it from the Recycle Bin by hand, the same file twice in the
list), references to it answer `duplicate`.

## 9. A Mac nobody sits at

Unchanged in what it promises. **Keep unlocked while this Mac is awake** is in force only while the setting is on,
agent access is on, exactly one database is open, agents may use it, and no Chrome passwords are shown. With a second
database open the usual locking applies to both.

## In the core library

Read and merged in every build, so the App Store app does not undo on one Mac what the downloaded app decided on
another:

| | Key | Merge |
|---|---|---|
| The switch | `PasswordPie.AgentAccess` | Later `at`; same second, off |
| Moved away | `PasswordPie.MovedAway` | Per item, later `at`; same second, away. Then the rule in section 8 |

`VaultMove` (the two halves of a move, on the decrypted documents, with attachments carried into the destination's own
pool as a merge carries them) is in the core library too, and tested there with real files.

## Decisions

Where the requirement left a choice, the one that hands out less was taken:

1. The migration turns a switch on only where agents were in use, and writes off into other databases that hold old
   sharing.
2. Turning a switch off removes that file's standing permissions.
3. A waiting save for an existing item stays in that item's database.
4. An item moved into a database whose switch is off arrives unshared.
5. A new-item save waits while a hinted database is closed, rather than making what may be a second item.
6. Locked with nothing hinted answers `locked` at once and raises no lock screen.
7. The source's copy is deleted for good, not put in its Recycle Bin.
8. Revoke All does not reach a closed database, and says so.
9. The switch is turned without Touch ID, as sharing is: both are the owner's own clicks in an unlocked PasswordPie,
   and neither hands anything out by itself.

## What remains

- A database's files from before (`.snapshot`, `.before-merge-…`) still hold a moved item until they are replaced.
- A copy of the source that never meets the others again keeps the item.
- Same-user code that puts an older copy of a database file back brings back its switch, sharing and grants, as it
  does today for sharing and grants.
- Before the migration has run on a Mac, the preference naming the agents database decides which switch is turned on.
- The list of items changed on both Macs is shown for the current database only, as today; a moved item that came
  back in another open database is in that file's Recycle Bin and on its list, and is shown when that database is the
  current one.

## Stages

Each stage is one pull request, merges on its own and leaves `main` consistent. Until the last one, 0.4.0 is not
released.

| Stage | What | Until the next stage |
|---|---|---|
| 1. The switch | `PasswordPie.AgentAccess` and its merge; the hint; the migration; the pane's switch for the agents database | Still one agents database; it serves only while its switch is on |
| 2. Every database with its switch on | Sharing, references, `duplicate`, waiting, saves, the pane by database, keep-unlocked | Standing permissions were made and used only for requests whose items were all in the default database for agent saves; any other request asked each time (replaced by stage 3) |
| 3. Standing permissions by database | One grant per database, coverage per secret, the pane by database, Revoke All | |
| 4. Move | `VaultMove`, `PasswordPie.MovedAway` and the merge rule, the dialog, the list's wording | |

## Tests

Every property below gets a test that fails when the code that keeps it is removed.

- **The switch**: off without a record; a forged preference or hint turns nothing on; the migration turns on today's
  agents database only where agents were in use, once, and writes off into a database with old sharing; merge keeps
  the later decision and off on a tie; turning it off removes the file's grants; the App Store build merges the record.
- **References**: an item of a database whose switch is off is not found and cannot be shared, whatever its file says;
  a match in each of two databases is `ambiguous`; the same UUID in two is `duplicate` for an id and for a path; a
  found reference does not wait for a locked database; one that is not found waits for a hinted database and for no
  other; nothing hinted and locked answers at once; sharing an item writes nothing into any other file.
- **Standing permissions**: one approval over two databases writes one grant into each file, each naming only its own
  items; no title, folder or UUID of one database is in the other file's bytes after decryption; a request is covered
  only when each secret has a grant in its own database; revoking one leaves the other; a closed database's grant does
  not count; Revoke All reports the closed databases.
- **Saves**: a change is kept in the item's database, a new item in the default one; a default database whose switch
  is off refuses.
- **Move**: the destination holds the item before the source loses it; a failed first write changes nothing; a failed
  second write answers `duplicate` and a second Move finishes; with and without history; attachments; sharing by item,
  by a shared destination folder, and unshared into a database whose switch is off; the source's grants for it are
  gone; the item is not in the source's Recycle Bin.
- **Not coming back**: the other Mac's later change to a moved item ends in the source's Recycle Bin and on the list,
  the same whichever copy is merged into which, and stays there through further merges; an unchanged copy is removed;
  a move back clears the mark.

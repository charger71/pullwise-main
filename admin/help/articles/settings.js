// Help article: see admin/help/topics.js. Markdown, as admin/help/markdown.js reads it.
export default String.raw`
**Shop Settings** (owners only) is your shop's details and rules. One **Save Settings** button covers every tab but **Distributors**, which saves each change as you make it.

![Shop Settings → Shop](settings-shop)

## The Tabs

- **Shop**: name, contact details, address and map, opening hours and holiday hours, and a **Notice for staff** shown at the top of every admin screen.
- **Logo, Colors & Fonts**: your logo, colors and fonts. A readability check warns when text would be hard to read.

## Layout

**Logo, Colors & Fonts → Layout** picks how your website is laid out. Pick one of each and press **Save Settings**; your logo, colors and fonts apply to every layout.

- **Top navigation**: **Classic** (announcement and search strip, logo on the left), **Centered** (big logo in the middle, menu underneath) or **Bold bar** (one bar in your accent color, search behind an icon).
- **Home page banner**: **Banner** (headline over your accent color or banner photo), **Split** (headline beside your banner photo), **This week's covers** (six of this week's new covers, filled in for you; the New This Week shelf starts after them) or **Slim** (one line, so your own top block comes first).
- **Footer**: **Full** (address, hours, social and links), **Simple** (one line of links and your address with today's hours) or **Sign-up first** (your newsletter sign-up leads).

> **Tip:** Split needs a banner photo and Sign-up first needs a newsletter sign-up (Emails → Weekly Email Signup). Without them the site shows the Banner and the Simple footer instead.
- **Online**: social links, whether live chat is used at all, analytics, and footer code (such as an email signup form).
- **Pre-Orders & Stock**: **Copies per customer per title**, **Hold reservations after arrival (days)**, the shop's time zone, and **Reservations close on** / **At**: the day and time (midnight unless you set one) before each order cutoff (FOC) that customers' pull lists close. The Pre-Orders page, pull lists, the weekly email, reminders and any page text with \`{cutoff_day}\` and \`{cutoff_time}\` follow it.
- **Distributors**: which distributors you order from, and what customers see for the rest. See Distributors below.
- **Pickups & Accounts**: pausing for unclaimed books and verifying new accounts. See [Approvals, unclaimed books and pauses](#help/accounts).

![Logo, Colors & Fonts](settings-look)

![Pre-Orders & Stock](settings-stock)

> **Tip:** only one person should edit Shop Settings at a time. Saving overwrites the page, so if two people have it open, the last save wins.

## Distributors

**Shop Settings → Distributors** says which distributors your shop orders from, which one gets a book that more than one carries, and where each publisher's books come from. Only owners can change it. Each change saves at once and titles move within a second or two, so there's no Save button on this tab.

If the tab says "Distributor choices aren’t turned on for this shop yet", each title is ordered from the distributor it came with. Contact Pullwise to turn the choices on.

![Shop Settings → Distributors](settings-distributors)

**Your Shop** gives each distributor one of three choices:

- **We order from them**: customers can reserve and follow their titles, and they're on your order lists.
- **Show, ask in store**: their titles stay on your website with "Ask in store" in place of the buttons. Customers can't reserve or follow them online.
- **Don’t show**: their titles leave your website, copies already on your shelf too.

A title more than one distributor carries stays orderable while you order from any of them, unless copies of it were already on order from the one you turn off: it then stays with that one. Turning a distributor off opens a box first that counts what changes: the titles only they carry, the customers and copies already reserved on them, and the store copies already entered that won't be ordered. Pick what customers should see for those titles, then **Stop Ordering from …**. For the last distributor you order from, tick **I understand** first. Reservations are never removed: they stay on customers' lists, and those not already sent are listed under **Ordering → Can’t Order** (see [Reservations and Title Statuses](#help/ordering)). Titles already sent to that distributor stay on order until they arrive.

**When More Than One Carries a Book** is your order of preference: a book goes to the first distributor on the list that carries it, unless its publisher has a choice (below). Move one up or down with the arrows; **Use Default** puts back the default order. Distributors set different cutoffs and prices for the same book, so a title that moves takes the other distributor's code, price, cutoff and release date (a title already out takes only the code). A title with copies already on order never moves.

**Publisher Choices** overrides that list for one publisher. Some publishers have a default choice, shown as **Default: …** on their row (such as DC from Lunar); the rest start on your list. Pick where a publisher's issues (titles in Comics) and trades (titles in Trades and Omnibuses) come from, under **Issues From** and **Trades From**. Use **Add a Publisher** for one not listed yet, and **Use Default** on its row to put back the default choice. A publisher spelled several ways in the sheets is one row.

With the keyboard, a choice in a menu saves when you press **Enter** or leave the menu; **Escape** puts back what was saved.

> **Tip:** turning a distributor back on doesn't bring everything back. A title that moved to another distributor while it was off, and whose cutoff at the first one has passed since, stays where it is. Titles that move count as updated, so they can move up the newest titles on your home page. A title that comes out later from its new distributor is marked **Delayed** in customers' next weekly email; change it back before that email goes out and nobody is told, except about titles that have to stay with the new distributor because the first one's cutoff has passed.

The tab shows who changed it last and when. **All Changes** lists every change, and they're also on **Staff → Change Log** under Distributors.

### When Pullwise Changes a Default

Pullwise sets the default order and the default publisher choices, and sometimes changes one. Wherever you use the default, your shop follows the new one with its next hourly update, and titles that aren't on order yet can move. A note at the top of the admin then says what changed, such as "Pullwise changed the default for DC trades to PRH; your DC trades now go to PRH." There's no note when the change makes no difference to your shop.

- To keep the new default, do nothing. **Dismiss** takes the note away for everyone in the shop.
- To go your own way, an owner presses **Review Distributor Settings** and sets the order or that publisher's choice. The note goes away once it no longer describes your shop.
- A setting you've made yourself stays as you set it when a default changes, until you press **Use Default**.

:::catalog
### Default Changes (Master Catalog)

On the master catalog, **Shop Settings → Distributors** sets the defaults for every shop. Nothing there reaches a shop until you press **Apply**.

1. Change **Default Order** or **Default Publisher Choices**. Each edit is saved as a draft, shared by all the catalog's owners, and listed under "changes not applied". A publisher's trades with no default of their own are **Same as issues**.
2. Press **Check Reach**. It asks every shop what the draft would do there, without changing anything, and shows the titles that would move and the customers and copies reserved on them. If it hasn't finished after 10 minutes, press **Try Again**.
3. Press **Apply**. Each shop gets the change with its next hourly update. If a shop couldn't be checked, you're asked before it's applied.

Editing the draft clears the reach, and a reach more than an hour old has to be checked again. **Discard** deletes the whole draft at once, for every owner, without asking. A shop whose rule is off moves nothing now and follows the new defaults when it's switched on.
:::

## Locations

A shop with more than one location manages them on **Locations** (Utilities). Each location then gets its own Today tab on the Dashboard, and is picked at the top of Ordering.
`;

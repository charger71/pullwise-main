// Help article: see admin/help/topics.js. Markdown, as admin/help/markdown.js reads it.
export default String.raw`
On new-release day, tell Pullwise what came in. Customers then see their books as ready for pickup, and the "your books are in" email can go out.

## Mark Books Ready

Open **Ordering → Received**.

![Ordering → Received](received)

1. Every title releasing this week is listed, with the copies customers reserved and the store's own copies on order. Tick **Only titles with copies coming** to hide the rest.
2. Select what came in. Titles out this week that have copies coming start selected; **Select All** and **Clear** help with the rest. Unselect anything that didn't arrive or came up short.
3. Click **Mark … ready**.

![The Mark ready button](received-mark-ready)

Customers' copies become **Ready**, and the hold window starts today (its length is set in **Shop Settings → Pre-Orders & Stock**). The store's own copies are marked received.

> **Tip:** titles with no release date, from earlier weeks, or only re-ordered aren't selected for you. Select them by hand when they arrive.

Copies marked ordered on **Can't Order** (got another way) are listed here like any others, with the customers' copies, so mark them ready the same way when they come in.

## Hand Books Over

When a customer collects, mark their titles **picked up**: open them on [Customers](#help/customers), or use **Pickup Code** there to find them from the code on their phone. A scan opens their pull list and lists what's ready, with one button to mark it all picked up.

## Re-order

**Re-order** is for ordering a title after its cutoff: trades and omnibuses stay in print, and Coming Soon titles (past their cutoff, not out yet) are where most re-orders happen.

Customers can order a copy of a trade or omnibus themselves, any time after its pre-order window, from the title's details on the site or in the app. Comics go out of print, so re-ordering one is staff only: when a customer asks, add it here for them.

![Ordering → Re-order](reorder)

1. Search the catalog and pick the title.
2. Choose the copies and who they're for: the shelf, or a customer (it goes on their pull list).
3. Add it to the re-order list, export the list for the distributor, then mark it ordered.

When re-ordered copies arrive, mark customers' copies ready on **Received**, and shelf copies received on **Re-order**.

A title your shop can't order (no distributor you order from carries it) can still be added: Re-order asks first. It shows a **Can’t order** label and is left out of the list's export and its Mark Ordered. A customer's copies of it are on **Ordering → Can't Order**. For shelf copies, once you've ordered them another way, click **Mark Ordered** on the title's row, then mark them received here when they arrive.
`;

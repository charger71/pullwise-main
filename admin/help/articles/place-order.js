// Help article: see admin/help/topics.js. Markdown, as admin/help/markdown.js reads it.
export default String.raw`
At each order cutoff (FOC) you tell the distributors how many copies of each title to send. Pullwise adds up what customers reserved, plus the store's own shelf copies, so you only check and send.

## 1. Enter the Store's Own Copies

Open **Ordering → Store Order**. It lists every title for one cutoff and distributor, A to Z, whether customers reserved it or not. A shop with more than one location picks the **Location** at the top first: store copies are entered per location.

![Ordering → Store Order](store-order)

- Type how many copies the store wants for its shelves in **Store**. Each number saves as you type; **Enter** moves to the next title.
- A title starts at last issue's number (or the series' every-issue number, if you set one). That number is ordered unless you change it; **0** orders none.
- **Customers** is what customers reserved. **Copies** is the total that goes to the distributor.

## 2. Check the Order

Open **Place Order**. It shows the copies to order per title for each cutoff.

![Ordering → Place Order](place-order)

> **Tip:** accounts waiting for approval and paused pull lists aren't counted. A note at the top says how many copies that leaves out.

## 3. Get the File for the Distributor

In the **Distributor Order List** box, pick **one cutoff** and **Lunar** or **PRH**:

- **Lunar:** click **Download Lunar File**, then upload it on Lunar's **Upload FOC Edits** page (only that page: it sets each title to the full total).
- **PRH:** click **Get PRH Lines** and paste them into PRH's cart. PRH takes a limited number of lines at a time, so they come in numbered batches.
- Other distributors: use **Export CSV** or **Export PDF**.

![Lunar picked for one cutoff](place-order-lunar)

## 4. Mark It Ordered

After you've placed the order on the distributor's site, click **Mark … copies ordered** on that cutoff. Its titles move to **Ordered** on every customer's list, and Pullwise records what was sent.

If numbers change after that (a late reservation, a changed store number), the changed titles come back to the top with what was sent and how far the total has moved, so you can send the difference.

> **Tip:** exports always use the latest numbers. Click **Refresh** in the box if the page has been open a while.

## Titles You Can't Order

When your shop has distributor choices turned on (**Shop Settings → Distributors**), a title no distributor you order from carries leaves Store Order and Place Order, so nobody orders it by mistake. Its copies aren't in any total on these screens. Customers' reservations for it are on **Ordering → Can't Order** instead: see [Reservations and Title Statuses](#help/ordering).

- A title already sent to a distributor stays on Place Order until it arrives, even after you stop ordering from them. Store Order keeps listing that distributor while it has titles sent to it whose cutoff hasn't passed, so you can see and change the store's copies.
- A title whose copies you marked ordered on Can't Order (got another way) leaves Can't Order and isn't on Place Order. Store Order shows it, read-only with a **Can’t order** label, only while it still lists that distributor (see above). After the cutoff it's under **Past Orders**.

> **Tip:** if you turn a distributor back on, copies you marked ordered on Can't Order are on a title you can order again, with nothing sent, so Place Order asks for them again. For PRH, click the title's **Sent** and set it to the copies you already have. Lunar's file always holds each title's full total, those copies included: change that title on Lunar's site if you don't want them twice.
`;

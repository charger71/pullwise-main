// Runs the reach job's own code (tools/default-reach.mjs checkReach) for default_change_end_to_end.test.sql, whose database
// isn't committed and so can't be reached from here: psql calls this twice, carrying the answers between the two.
//   DRAFT=<default_draft row>                    prints the changes the job asks the shop about
//   DRAFT=… PREVIEW=<default_change_preview()>   prints the reach the job saves on the draft
import { checkReach } from '../../tools/default-reach.mjs';

const draft = JSON.parse(process.env.DRAFT);
const preview = process.env.PREVIEW ? JSON.parse(process.env.PREVIEW) : null;
const catalog = { id: 'catalog' };
let asked;
let saved;

const client = async (shop) => ({
  from: () => ({ select: () => ({ eq: () => ({ maybeSingle: async () => ({ data: shop === catalog ? draft : { shop_name: 'Test Shop' }, error: null }) }) }) }),
  rpc: async (name, args) => {
    if (name === 'default_change_preview') {
      asked = args.p_changes;
      return { data: preview, error: null };
    }
    if (name !== 'catalog_save_reach') throw new Error(`The job called ${name}.`);
    saved = args.p_reach;
    return { data: true, error: null };
  },
});

await checkReach({ version: draft.version, shops: [catalog, { id: 'shop' }], catalog }, { client, log: () => {} });
process.stdout.write(JSON.stringify(preview ? saved : asked));

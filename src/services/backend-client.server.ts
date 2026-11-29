import type { SupabaseClient } from "@supabase/supabase-js";
import { supabaseAdmin as generatedAdmin } from "@/integrations/supabase/client.server";
import type { Database } from "./backend-schema";

/** Load dynamically inside verified privileged handlers only. */
export const supabaseAdmin = generatedAdmin as unknown as SupabaseClient<Database>;
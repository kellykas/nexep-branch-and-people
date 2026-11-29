import type { SupabaseClient } from "@supabase/supabase-js";
import { supabase as generatedClient } from "@/integrations/supabase/client";
import type { Database } from "./backend-schema";

/**
 * FinDesk's expected migration contract, distinct from a newly connected empty
 * database's generated snapshot. This does not create tables or bypass RLS;
 * missing migrations remain explicit service errors until initialization.
 */
export const supabase = generatedClient as unknown as SupabaseClient<Database>;
// WorkNest · inviter-membre (option A du 02/12 ; nouvelles clés Supabase le 09/12, risque R14)
// L'office manager ou la fondatrice invite une personne dont la fiche existe déjà dans « utilisateurs ».
// La clé secrète reste sur le serveur (variables d'environnement fournies par Supabase), jamais dans l'application.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const repondre = (status: number, corps: Record<string, unknown>) =>
  new Response(JSON.stringify(corps), { status, headers: { ...cors, "Content-Type": "application/json" } });

// Nouvelles clés (sb_publishable, sb_secret) nommées « default » ; repli sur les anciennes si elles sont absentes.
const lireCle = (variable: string, nom: string): string | undefined => {
  try { return JSON.parse(Deno.env.get(variable) ?? "{}")[nom]; } catch { return undefined; }
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return repondre(405, { erreur: "Méthode non autorisée" });

  const url = Deno.env.get("SUPABASE_URL")!;
  const nouvellePublique = lireCle("SUPABASE_PUBLISHABLE_KEYS", "default");
  const nouvelleSecrete = lireCle("SUPABASE_SECRET_KEYS", "default");
  const anon = nouvellePublique ?? Deno.env.get("SUPABASE_ANON_KEY")!;
  const service = nouvelleSecrete ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  console.log("inviter-membre : cles " + (nouvellePublique && nouvelleSecrete ? "nouvelles" : "anciennes (repli)"));
  const jeton = req.headers.get("Authorization") ?? "";

  // 1. Qui appelle ? On interroge la base avec le jeton de l'appelant : la RLS et est_equipe() s'appliquent.
  const appelant = createClient(url, anon, { global: { headers: { Authorization: jeton } } });
  const { data: equipe, error: errRole } = await appelant.rpc("est_equipe");
  if (errRole) return repondre(401, { erreur: "Session invalide : reconnectez-vous." });
  if (equipe !== true) return repondre(403, { erreur: "Seuls l'office manager et la fondatrice peuvent inviter un membre." });

  // 2. Quelle fiche ?
  let corps: { utilisateur_id?: string; redirect_to?: string } = {};
  try { corps = await req.json(); } catch { return repondre(400, { erreur: "Requête illisible." }); }
  if (!corps.utilisateur_id) return repondre(400, { erreur: "Identifiant de la fiche manquant." });

  const admin = createClient(url, service);
  const { data: fiche, error: errFiche } = await admin
    .from("utilisateurs")
    .select("id, email, prenom, auth_id, fin_relation")
    .eq("id", corps.utilisateur_id)
    .maybeSingle();
  if (errFiche || !fiche) return repondre(404, { erreur: "Fiche introuvable." });
  if (fiche.auth_id) return repondre(409, { erreur: "Cette personne a déjà un compte." });
  const aujourdhui = new Date().toISOString().slice(0, 10);
  if (fiche.fin_relation && fiche.fin_relation < aujourdhui) return repondre(409, { erreur: "Ce membre n'est plus actif : invitation impossible." });

  // 3. Invitation : Supabase envoie l'email ; le déclencheur rattacher_compte relie le compte à la fiche.
  const { error: errInvit } = await admin.auth.admin.inviteUserByEmail(fiche.email, {
    redirectTo: corps.redirect_to,
    data: { prenom: fiche.prenom },
  });
  if (errInvit) return repondre(502, { erreur: "L'invitation n'a pas pu être envoyée : " + errInvit.message });

  return repondre(200, { ok: true, message: "Invitation envoyée à " + fiche.email + "." });
});

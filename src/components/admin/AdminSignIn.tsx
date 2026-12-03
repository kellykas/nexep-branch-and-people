import { useState, type FormEvent } from "react";
import { Eye, EyeOff } from "lucide-react";

import { BrandMark } from "@/components/auth/BrandMark";
import { LanguageToggle } from "@/components/layout/LanguageToggle";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { resetEmailSchema, signInSchema } from "@/domain/auth";
import { useBranding } from "@/hooks/use-branding";
import { useLanguage } from "@/hooks/use-language";
import { useSession } from "@/hooks/use-session";
import { requestPasswordReset } from "@/services/auth.service";

type Mode = "signin" | "reset";

/**
 * The super admin sign-in shown on /admin. It is a separate, darker card so the
 * platform console never looks like the customer or staff login.
 */
export function AdminSignIn() {
  const { signIn } = useSession();
  const { t } = useLanguage();
  const { appName } = useBranding();
  const [mode, setMode] = useState<Mode>("signin");
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [reveal, setReveal] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [pending, setPending] = useState(false);

  const resetting = mode === "reset";

  function switchMode(next: Mode) {
    setMode(next);
    setError(null);
    setNotice(null);
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError(null);
    setNotice(null);

    if (resetting) {
      const parsed = resetEmailSchema.safeParse({ email });
      if (!parsed.success) {
        setError(parsed.error.issues[0]?.message ?? t("Check your details and try again."));
        return;
      }
      setPending(true);
      try {
        await requestPasswordReset(parsed.data.email);
        setNotice(t("If an account exists for that email, a reset link is on its way."));
        setMode("signin");
      } catch (caught) {
        setError(caught instanceof Error ? caught.message : t("Sign-in failed. Try again."));
      } finally {
        setPending(false);
      }
      return;
    }

    const parsed = signInSchema.safeParse({ email, password });
    if (!parsed.success) {
      setError(parsed.error.issues[0]?.message ?? t("Check your details and try again."));
      return;
    }
    setPending(true);
    try {
      await signIn(parsed.data.email, parsed.data.password);
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : t("Sign-in failed. Try again."));
    } finally {
      setPending(false);
    }
  }

  return (
    <div className="flex min-h-dvh items-center justify-center bg-[radial-gradient(circle_at_30%_20%,#1fb35a_0%,#136b3a_45%,#0a2a1a_100%)] p-4">
      <div className="w-full max-w-[480px] rounded-[22px] bg-[#111a2e] p-8 text-white shadow-[0_30px_80px_-30px_rgba(0,0,0,0.6)] sm:p-10">
        <div className="flex items-start justify-between gap-4">
          <div className="flex flex-col gap-2">
            <BrandMark />
            <span className="text-[11px] font-semibold uppercase tracking-[0.2em] text-slate-400">
              {t("Admin Console")}
            </span>
          </div>
          <LanguageToggle />
        </div>

        <h1 className="mt-8 text-[26px] font-semibold tracking-tight">
          {resetting ? t("Reset your password") : t("Welcome back")}
        </h1>
        <p className="mt-2 text-sm text-slate-400">
          {resetting
            ? t("We will email you a link to set a new one.")
            : t("Sign in with your staff account.")}
        </p>

        <form className="mt-7 space-y-4" onSubmit={handleSubmit}>
          {error && (
            <div role="alert" className="rounded-xl border border-red-400/40 bg-red-500/10 px-3 py-2 text-sm text-red-200">
              {error}
            </div>
          )}
          {notice && (
            <div role="status" className="rounded-xl border border-slate-600 bg-slate-800/60 px-3 py-2 text-sm text-slate-200">
              {notice}
            </div>
          )}

          <div className="space-y-1.5">
            <Label htmlFor="admin-email" className="text-xs font-medium text-slate-300">
              {t("Email")}
            </Label>
            <Input
              id="admin-email"
              type="email"
              autoComplete="email"
              autoCapitalize="none"
              spellCheck={false}
              placeholder={`you@${appName.toLowerCase().replace(/\s+/g, "")}.net`}
              value={email}
              onChange={(event) => setEmail(event.target.value)}
              required
              className="h-12 rounded-xl border-0 bg-slate-100 px-3.5 text-sm text-slate-900 placeholder:text-slate-400"
            />
          </div>

          {!resetting && (
            <>
              <div className="space-y-1.5">
                <Label htmlFor="admin-password" className="text-xs font-medium text-slate-300">
                  {t("Password")}
                </Label>
                <div className="relative">
                  <Input
                    id="admin-password"
                    type={reveal ? "text" : "password"}
                    autoComplete="current-password"
                    autoCapitalize="none"
                    autoCorrect="off"
                    spellCheck={false}
                    placeholder="••••••••"
                    value={password}
                    onChange={(event) => setPassword(event.target.value)}
                    required
                    className="h-12 rounded-xl border border-emerald-500/60 bg-[#0b1322] pl-3.5 pr-11 text-sm text-white placeholder:text-slate-500"
                  />
                  <button
                    type="button"
                    onClick={() => setReveal((current) => !current)}
                    aria-label={t(reveal ? "Hide password" : "Show password")}
                    aria-pressed={reveal}
                    className="absolute right-1.5 top-1/2 flex h-9 w-9 -translate-y-1/2 cursor-pointer items-center justify-center rounded-lg text-slate-400 hover:text-white"
                  >
                    {reveal ? <EyeOff className="h-4 w-4" /> : <Eye className="h-4 w-4" />}
                  </button>
                </div>
              </div>
            </>
          )}

          <Button
            type="submit"
            disabled={pending}
            className="mt-2 h-12 w-full rounded-xl bg-[#22c55e] text-sm font-semibold text-white hover:bg-[#16a34a]"
          >
            {pending ? t(resetting ? "Sending…" : "Signing in…") : t(resetting ? "Send reset link" : "Sign in")}
          </Button>
        </form>

        <div className="mt-5 text-center">
          <button
            type="button"
            onClick={() => switchMode(resetting ? "signin" : "reset")}
            className="cursor-pointer text-sm text-slate-400 hover:text-white"
          >
            {resetting ? t("Back to sign in") : t("Forgot password?")}
          </button>
        </div>
      </div>
    </div>
  );
}

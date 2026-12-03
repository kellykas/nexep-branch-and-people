import { useState, type FormEvent } from "react";
import { Navigate } from "@tanstack/react-router";
import { Eye, EyeOff } from "lucide-react";

import { BrandMark } from "@/components/auth/BrandMark";
import { LoginShowcase } from "@/components/auth/LoginShowcase";
import { LanguageToggle } from "@/components/layout/LanguageToggle";
import { resetEmailSchema, signInSchema } from "@/domain/auth";
import {
  EMPTY_COMPANY_APPLICATION,
  normalizeCompanyApplication,
  validateCompanyApplication,
} from "@/domain/companyApplications";
import { useBranding } from "@/hooks/use-branding";
import { useLanguage } from "@/hooks/use-language";
import { useSession } from "@/hooks/use-session";
import { authErrorMessage, requestPasswordReset } from "@/services/auth.service";
import { submitCompanyApplication } from "@/services/company-applications.service";

type Mode = "signin" | "reset" | "register";

const FIELD =
  "h-12 w-full rounded-md border border-[#1f3d2e] bg-[#0d2119] px-3.5 text-sm text-white placeholder:text-slate-500 focus:border-[#3ddc6f] focus:outline-none";

const BUTTON =
  "h-12 w-full cursor-pointer rounded-md bg-[#3ddc6f] text-sm font-semibold text-[#052e16] hover:bg-[#2fc75f] disabled:opacity-60";

const MIN_PASSWORD_LENGTH = 12;

/**
 * Sign-in for client companies at /portal, styled like the company login: a dark
 * green card with the brand, email and password fields, a green Login button and
 * a register link. The register form asks a business for its own portal.
 */
export function CompanySignIn() {
  const { status, signIn } = useSession();
  const { t } = useLanguage();
  const { appName } = useBranding();
  const [mode, setMode] = useState<Mode>("signin");
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [reveal, setReveal] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [pending, setPending] = useState(false);

  const [agencyName, setAgencyName] = useState("");
  const [ownerName, setOwnerName] = useState("");
  const [registerEmail, setRegisterEmail] = useState("");
  const [phone, setPhone] = useState("");
  const [address, setAddress] = useState("");
  const [registerPassword, setRegisterPassword] = useState("");

  if (status === "signed_in") return <Navigate to="/" />;

  const resetting = mode === "reset";
  const registering = mode === "register";

  function switchMode(next: Mode) {
    setMode(next);
    setError(null);
    setNotice(null);
  }

  async function handleRegister() {
    const clean = normalizeCompanyApplication({
      ...EMPTY_COMPANY_APPLICATION,
      companyName: agencyName,
      contactName: ownerName,
      email: registerEmail,
      phone,
      message: address ? `Address: ${address.trim()}` : "",
    });
    const problem = validateCompanyApplication(clean);
    if (problem) {
      setError(t(problem));
      return;
    }
    if (!address.trim()) {
      setError(t("Enter your agency address."));
      return;
    }
    if (registerPassword.length < MIN_PASSWORD_LENGTH) {
      setError(t("Use a password of at least 12 characters."));
      return;
    }
    setPending(true);
    try {
      await submitCompanyApplication({
        ...EMPTY_COMPANY_APPLICATION,
        companyName: clean.companyName,
        contactName: clean.contactName,
        email: clean.email,
        phone: clean.phone,
        message: clean.message,
      });
      setNotice(
        t("Your request is in. We will review it and reply to {email}.", {
          email: clean.email,
        }),
      );
      setAgencyName("");
      setOwnerName("");
      setRegisterEmail("");
      setPhone("");
      setAddress("");
      setRegisterPassword("");
      setMode("signin");
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : t("Sign-in failed. Try again."));
    } finally {
      setPending(false);
    }
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError(null);
    setNotice(null);

    if (registering) {
      await handleRegister();
      return;
    }

    if (resetting) {
      const parsed = resetEmailSchema.safeParse({ email });
      if (!parsed.success) {
        setError(parsed.error.issues[0]?.message ?? t("Check your details and try again."));
        return;
      }
      setPending(true);
      try {
        await requestPasswordReset(parsed.data.email);
        // Neutral on purpose: the screen must not reveal whether the account exists.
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
      const message = caught instanceof Error ? caught.message : t("Sign-in failed. Try again.");
      // An approved admin gets a one-time setup link, not a password, so a wrong
      // password and a password not yet set look the same to Supabase. Say both.
      setError(
        message === authErrorMessage("Invalid login credentials")
          ? t("Incorrect email or password. If you were just approved, open the setup link we sent you to set your password first.")
          : message,
      );
    } finally {
      setPending(false);
    }
  }

  const heading = resetting
    ? t("Reset your password")
    : registering
      ? t("Register your agency")
      : t("Sign in");

  const subheading = resetting
    ? t("We will email you a link to set a new one.")
    : registering
      ? t("Apply for your own portal. We review every request before it is opened.")
      : t("Sign in with your {app} account", { app: appName });

  return (
    <div className="flex min-h-dvh justify-center bg-background p-4 sm:p-6 lg:p-8">
      <div className="m-auto grid w-full max-w-[1180px] overflow-hidden rounded-[20px] shadow-[0_40px_90px_-50px_rgba(0,0,0,0.6)] lg:grid-cols-2">
        <div className="flex flex-col bg-[#081a12] p-6 text-white sm:p-10 lg:min-h-[560px]">
          <div className="flex items-center justify-between gap-3">
            <BrandMark />
            <LanguageToggle />
          </div>

          <div className="flex flex-1 flex-col justify-center pb-10 pt-8">
            <div className="mx-auto w-full max-w-[380px]">
              <h1 className="text-center text-[28px] font-semibold tracking-tight">{heading}</h1>
              <p className="mt-2 text-center text-sm text-slate-400">{subheading}</p>

              <form className="mt-8 space-y-4" onSubmit={handleSubmit}>
                {error && (
                  <div role="alert" className="rounded-md border border-red-400/40 bg-red-500/10 px-3 py-2 text-sm text-red-200">
                    {error}
                  </div>
                )}
                {notice && (
                  <div role="status" className="rounded-md border border-slate-600 bg-slate-800/60 px-3 py-2 text-sm text-slate-200">
                    {notice}
                  </div>
                )}

                {registering && (
                  <>
                    <label htmlFor="register-agency" className="sr-only">{t("Agency name")}</label>
                    <input
                      id="register-agency"
                      placeholder={t("Agency name")}
                      autoComplete="organization"
                      value={agencyName}
                      onChange={(event) => setAgencyName(event.target.value)}
                      required
                      className={FIELD}
                    />

                    <label htmlFor="register-owner" className="sr-only">{t("Owner name")}</label>
                    <input
                      id="register-owner"
                      placeholder={t("Owner name")}
                      autoComplete="name"
                      value={ownerName}
                      onChange={(event) => setOwnerName(event.target.value)}
                      required
                      className={FIELD}
                    />

                    <label htmlFor="register-email" className="sr-only">{t("Email")}</label>
                    <input
                      id="register-email"
                      type="email"
                      placeholder={t("Email")}
                      autoComplete="email"
                      autoCapitalize="none"
                      value={registerEmail}
                      onChange={(event) => setRegisterEmail(event.target.value)}
                      required
                      className={FIELD}
                    />

                    <label htmlFor="register-phone" className="sr-only">{t("Phone")}</label>
                    <input
                      id="register-phone"
                      type="tel"
                      placeholder={t("Phone")}
                      autoComplete="tel"
                      value={phone}
                      onChange={(event) => setPhone(event.target.value)}
                      className={FIELD}
                    />

                    <label htmlFor="register-address" className="sr-only">{t("Address")}</label>
                    <input
                      id="register-address"
                      placeholder={t("Address")}
                      autoComplete="street-address"
                      value={address}
                      onChange={(event) => setAddress(event.target.value)}
                      required
                      className={FIELD}
                    />

                    <label htmlFor="register-password" className="sr-only">{t("Password (12+ characters)")}</label>
                    <input
                      id="register-password"
                      type="password"
                      placeholder={t("Password (12+ characters)")}
                      autoComplete="new-password"
                      value={registerPassword}
                      onChange={(event) => setRegisterPassword(event.target.value)}
                      required
                      className={FIELD}
                    />

                    <button type="submit" disabled={pending} className={BUTTON}>
                      {pending ? t("Sending…") : t("Submit")}
                    </button>
                    <button
                      type="button"
                      onClick={() => switchMode("signin")}
                      className="w-full cursor-pointer text-center text-sm text-slate-400 hover:text-white"
                    >
                      {t("Back to sign in")}
                    </button>
                  </>
                )}

                {!registering && (
                  <>
                    <label htmlFor="company-email" className="sr-only">
                      {t("Email Id")}
                    </label>
                    <input
                      id="company-email"
                      type="email"
                      autoComplete="email"
                      autoCapitalize="none"
                      spellCheck={false}
                      placeholder={t("Email Id")}
                      value={email}
                      onChange={(event) => setEmail(event.target.value)}
                      required
                      className={FIELD}
                    />
                  </>
                )}

                {!resetting && !registering && (
                  <>
                    <div className="relative">
                      <label htmlFor="company-password" className="sr-only">
                        {t("Password")}
                      </label>
                      <input
                        id="company-password"
                        type={reveal ? "text" : "password"}
                        autoComplete="current-password"
                        autoCapitalize="none"
                        autoCorrect="off"
                        spellCheck={false}
                        placeholder={t("Password")}
                        value={password}
                        onChange={(event) => setPassword(event.target.value)}
                        required
                        className={`${FIELD} pr-11`}
                      />
                      <button
                        type="button"
                        onClick={() => setReveal((current) => !current)}
                        aria-label={t(reveal ? "Hide password" : "Show password")}
                        aria-pressed={reveal}
                        className="absolute right-1.5 top-1/2 flex h-9 w-9 -translate-y-1/2 cursor-pointer items-center justify-center rounded-md text-slate-400 hover:text-white"
                      >
                        {reveal ? <EyeOff className="h-4 w-4" /> : <Eye className="h-4 w-4" />}
                      </button>
                    </div>

                    <div className="flex justify-end">
                      <button
                        type="button"
                        onClick={() => switchMode("reset")}
                        className="cursor-pointer text-sm text-white hover:underline"
                      >
                        {t("Forgot Password ?")}
                      </button>
                    </div>
                  </>
                )}

                {resetting && (
                  <div className="flex flex-col gap-3">
                    <button type="submit" disabled={pending} className={BUTTON}>
                      {pending ? t("Sending…") : t("Send reset link")}
                    </button>
                    <button
                      type="button"
                      onClick={() => switchMode("signin")}
                      className="cursor-pointer text-center text-sm text-slate-400 hover:text-white"
                    >
                      {t("Back to sign in")}
                    </button>
                  </div>
                )}

                {mode === "signin" && (
                  <button type="submit" disabled={pending} className={BUTTON}>
                    {pending ? t("Signing in…") : t("Login")}
                  </button>
                )}
              </form>

              {mode === "signin" && (
                <p className="mt-6 text-center text-sm text-slate-300">
                  {t("New agency?")}{" "}
                  <button
                    type="button"
                    onClick={() => switchMode("register")}
                    className="cursor-pointer font-medium text-[#3ddc6f] hover:underline"
                  >
                    {t("Register your agency")}
                  </button>
                </p>
              )}
            </div>
          </div>

          <div className="flex items-center justify-between gap-3 text-[11px] text-slate-500">
            <span>© {appName}</span>
            <span>{t("Kampala · Uganda")}</span>
          </div>
        </div>

        <LoginShowcase />
      </div>
    </div>
  );
}

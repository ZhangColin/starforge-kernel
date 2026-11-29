import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { ClerkProvider, Show, SignIn, SignUp, useClerk } from "@clerk/react";
import { publishableKeyFromHost } from "@clerk/react/internal";
import { dark } from "@clerk/themes";
import App from "./App.tsx";
import { APP_ENVIRONMENT, APP_PAGE_TITLE } from "./environment.ts";
import "./styles.css";

document.title = APP_PAGE_TITLE;
document.documentElement.dataset.environment = APP_ENVIRONMENT;

const clerkPubKey = publishableKeyFromHost(
  window.location.hostname,
  import.meta.env.VITE_CLERK_PUBLISHABLE_KEY,
);
const clerkProxyUrl = import.meta.env.VITE_CLERK_PROXY_URL;

const appearance = {
  theme: dark,
  options: {
    logoPlacement: "inside" as const,
    logoLinkUrl: "/",
    logoImageUrl: `${window.location.origin}/logo.svg`,
    socialButtonsPlacement: "bottom" as const,
  },
  variables: {
    colorPrimary: "#d58b4a",
    colorForeground: "#f4eee8",
    colorMutedForeground: "#a89f98",
    colorBackground: "#141210",
    colorInput: "#211d19",
    colorInputForeground: "#f4eee8",
    colorDanger: "#ef6a61",
    colorNeutral: "#54483e",
    fontFamily: "Inter, system-ui, sans-serif",
    borderRadius: "12px",
  },
};

function Landing() {
  return (
    <main className="auth-shell">
      <section className="auth-landing">
        <img src="/logo.svg" alt="星火内核" className="auth-logo" />
        <p className="auth-kicker">STARFORGE KERNEL</p>
        <h1>从第一句剧情，<br />到每一帧宇宙。</h1>
        <p>登录后进入漫剧生产工作台。项目、供应商凭据与生成任务均受账户保护。</p>
        <div className="auth-actions">
          <a className="auth-primary" href="/sign-in">登录工作台</a>
          <a className="auth-secondary" href="/sign-up">创建账户</a>
        </div>
      </section>
    </main>
  );
}

function AuthenticatedApp() {
  const { signOut } = useClerk();
  return (
    <>
      <button className="auth-sign-out" type="button" onClick={() => signOut({ redirectUrl: "/" })}>
        退出登录
      </button>
      <App />
    </>
  );
}

function Root() {
  const path = window.location.pathname;
  if (path.startsWith("/sign-in")) {
    return (
      <main className="auth-shell">
        <SignIn routing="path" path="/sign-in" signUpUrl="/sign-up" forceRedirectUrl="/" />
      </main>
    );
  }
  if (path.startsWith("/sign-up")) {
    return (
      <main className="auth-shell">
        <SignUp routing="path" path="/sign-up" signInUrl="/sign-in" forceRedirectUrl="/" />
      </main>
    );
  }
  return (
    <>
      <Show when="signed-in"><AuthenticatedApp /></Show>
      <Show when="signed-out"><Landing /></Show>
    </>
  );
}

createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <ClerkProvider
      publishableKey={clerkPubKey}
      proxyUrl={clerkProxyUrl}
      appearance={appearance}
      signInUrl="/sign-in"
      signUpUrl="/sign-up"
      localization={{
        signIn: { start: { title: "欢迎回来", subtitle: "登录以进入星火内核工作台" } },
        signUp: { start: { title: "创建账户", subtitle: "建立你的星火内核工作区" } },
      }}
    >
      <Root />
    </ClerkProvider>
  </StrictMode>,
);

// Invitación pendiente a un proyecto compartido: viene en el enlace
// (/proyecto/?unirse=CÓDIGO) y se guarda por si hay que iniciar sesión antes.
const INVITE_KEY = "donet.projectInvite.v1";
// Proyecto que abrir al llegar a la sección (tras unirse en la otra).
const OPEN_KEY = "donet.openProject.v1";

export function savePendingProjectInvite(code: string) {
  try {
    localStorage.setItem(INVITE_KEY, code);
  } catch {}
}

export function loadPendingProjectInvite(): string | null {
  try {
    return localStorage.getItem(INVITE_KEY);
  } catch {
    return null;
  }
}

export function clearPendingProjectInvite() {
  try {
    localStorage.removeItem(INVITE_KEY);
  } catch {}
}

export function requestOpenProject(id: string) {
  try {
    sessionStorage.setItem(OPEN_KEY, id);
  } catch {}
}

export function consumeOpenProject(): string | null {
  try {
    const id = sessionStorage.getItem(OPEN_KEY);
    sessionStorage.removeItem(OPEN_KEY);
    return id;
  } catch {
    return null;
  }
}

// En GitHub Pages la app vive bajo /donet, así que el enlace lleva esa base.
export const projectInviteLink = (code: string) =>
  `${window.location.origin}${process.env.NEXT_PUBLIC_BASE_PATH ?? ""}/proyecto/?unirse=${code}`;

"use client";

import { useEffect, useState } from "react";
import { createProjectInvite, joinProject, projectInviteInfo, type ProjectInvite } from "@/lib/supabase";
import { projectInviteLink } from "@/lib/projectInvite";
import { SPACES, type Project, type ProjectMember, type Space } from "@/lib/tasks";
import Dialog, { Select, fieldClass, labelClass } from "./Dialog";

const btnPrimary = "min-h-11 rounded-lg bg-accent px-5 text-sm font-bold text-white disabled:opacity-40";
const btnGhost = "min-h-11 rounded-lg px-4 text-sm font-semibold text-ink-soft hover:bg-track";
const btnDanger = "min-h-11 rounded-lg px-3 text-sm font-semibold text-danger hover:bg-track";

function Avatar({ name, small }: { name: string; small?: boolean }) {
  return (
    <span
      title={name}
      className={`grid shrink-0 place-items-center rounded-full bg-accent font-bold text-white ${
        small ? "h-5 w-5 border-2 border-bg text-[10px]" : "h-7 w-7 text-xs"
      }`}
    >
      {name.trim()[0]?.toUpperCase() ?? "?"}
    </span>
  );
}

// Proyecto compartido, en la línea de debajo del título: caritas pequeñas y «Con Bea,
// Marta» (como en la Compra). Abre la lista de personas; compartir va en Editar.
export function SharedWith({ people, me, onClick }: { people: ProjectMember[]; me: string; onClick: () => void }) {
  const others = people.filter((m) => m.userId !== me);
  return (
    <button
      onClick={onClick}
      title="Personas del proyecto"
      className="-my-2.5 flex min-h-11 min-w-0 items-center gap-1.5 rounded-lg text-sm text-muted hover:text-ink"
    >
      <span className="flex shrink-0 -space-x-1.5">
        {people.slice(0, 4).map((m) => (
          <Avatar key={m.userId} name={m.name} small />
        ))}
      </span>
      <span className="truncate">Con {others.map((m) => m.name).join(", ")}</span>
    </button>
  );
}

function PeopleList({
  project,
  people,
  me,
  onRemove,
}: {
  project: Project;
  people: ProjectMember[];
  me: string;
  onRemove?: (m: ProjectMember) => void;
}) {
  return (
    <ul className="flex flex-col gap-1">
      {people.map((m) => (
        <li key={m.userId} className="flex min-h-11 items-center gap-3 text-[15px] font-medium">
          <Avatar name={m.name} />
          <span className="min-w-0 flex-1 truncate">
            {m.name}
            {m.userId === me && <span className="text-muted"> (tú)</span>}
            {m.userId === project.ownerId && <span className="text-sm text-muted"> · Propietario</span>}
          </span>
          {onRemove && m.userId !== me && (
            <button type="button" onClick={() => onRemove(m)} className={btnGhost}>
              Quitar
            </button>
          )}
        </li>
      ))}
    </ul>
  );
}

// Compartir, dentro de Editar proyecto (solo quien lo creó y en proyectos de primer
// nivel): quién está, el enlace para invitar y dejar de compartir. El enlace se crea
// al desplegarlo.
export function SharePanel({
  project,
  people,
  me,
  myName,
  onInvited,
  onRemove,
  onStopSharing,
}: {
  project: Project;
  people: ProjectMember[];
  me: string;
  myName: string;
  onInvited: () => void; // al crear el primer enlace, quien lo crea queda apuntado
  onRemove: (m: ProjectMember) => void;
  onStopSharing: () => void;
}) {
  const shared = people.length > 1;
  const [link, setLink] = useState("");
  const [error, setError] = useState("");
  const [copied, setCopied] = useState(false);
  const canShare = typeof navigator !== "undefined" && !!navigator.share;

  useEffect(() => {
    createProjectInvite(project.id, myName || "Yo")
      .then((code) => {
        setLink(projectInviteLink(code));
        onInvited();
      })
      .catch(() => setError("No se ha podido crear el enlace. Inténtalo de nuevo."));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [project.id]);

  async function copy() {
    try {
      await navigator.clipboard.writeText(link);
      setCopied(true);
    } catch {}
  }

  return (
    <div className="flex flex-col gap-3">
      {shared && <PeopleList project={project} people={people} me={me} onRemove={onRemove} />}
      <p className="text-sm text-ink-soft">
        Envía este enlace a quien quieras que comparta el proyecto. Verá el proyecto, sus subproyectos y todas sus
        tareas, y podrá añadir, editar y completar tareas. Tendrá que entrar con su cuenta. Caduca en 7 días.
      </p>
      {error ? (
        <p role="alert" className="text-sm font-semibold text-danger">
          {error}
        </p>
      ) : (
        // El enlace y su botón de copiar, en la misma fila.
        <div className="flex items-center gap-2">
          <input
            readOnly
            data-no-autofocus
            value={link || "Creando enlace…"}
            aria-label="Enlace para compartir"
            onFocus={(e) => e.target.select()}
            className={`${fieldClass.replace("bg-sunk", "bg-bg")} min-w-0 flex-1 text-sm`}
          />
          <button type="button" onClick={copy} disabled={!link} className={`${btnGhost} shrink-0`}>
            {copied ? "¡Copiado!" : "Copiar"}
          </button>
        </div>
      )}
      {(shared || canShare) && (
        <div className="flex items-center justify-between gap-2">
          {shared ? (
            <button type="button" onClick={onStopSharing} className={btnDanger}>
              Dejar de compartir
            </button>
          ) : (
            <span />
          )}
          {canShare && (
            <button
              type="button"
              disabled={!link}
              onClick={() =>
                navigator
                  .share({ title: project.name, text: `Únete al proyecto «${project.name}» en doneT`, url: link })
                  .catch(() => {})
              }
              className={`${btnPrimary} shrink-0`}
            >
              Compartir
            </button>
          )}
        </div>
      )}
    </div>
  );
}

// Quién está en un proyecto compartido (desde las caritas de la cabecera). Quien se
// ha unido elige además en qué sección le sale y puede salir; quien es propietario
// invita o quita personas desde Editar proyecto.
export function ProjectPeopleDialog({
  project,
  people,
  me,
  onSpace,
  onLeave,
  onClose,
}: {
  project: Project;
  people: ProjectMember[];
  me: string;
  onSpace: (space: Space) => void;
  onLeave: () => void;
  onClose: () => void;
}) {
  const owner = project.ownerId === me;
  const mine = people.find((m) => m.userId === me);
  return (
    <Dialog title={`Personas de «${project.name}»`} onClose={onClose}>
      <PeopleList project={project} people={people} me={me} />
      {owner ? (
        <p className="border-t border-line pt-4 text-sm text-ink-soft">
          Para invitar a alguien más, quitar a alguien o dejar de compartirlo, usa el lápiz (Editar proyecto →
          Compartir).
        </p>
      ) : (
        <div className="flex flex-col gap-4 border-t border-line pt-4">
          <label className={labelClass}>
            Te sale en
            <Select value={mine?.space ?? project.space} onChange={(e) => onSpace(e.target.value as Space)}>
              {SPACES.map((s) => (
                <option key={s.id} value={s.id}>
                  {s.label}
                </option>
              ))}
            </Select>
          </label>
          <p className="text-sm text-ink-soft">
            Solo quien es propietario puede renombrarlo, borrarlo o crear subproyectos. Tus etiquetas en sus tareas solo
            las ves tú.
          </p>
          <div className="flex justify-start">
            <button
              type="button"
              onClick={() => {
                onClose();
                onLeave();
              }}
              className={btnDanger}
            >
              Salir del proyecto
            </button>
          </div>
        </div>
      )}
    </Dialog>
  );
}

// Al abrir un enlace de invitación: enseña el proyecto y pregunta el nombre y la sección.
export function JoinProjectDialog({
  code,
  space,
  defaultName,
  accessible,
  onJoined,
  onClose,
}: {
  code: string;
  space: Space;
  defaultName: string;
  accessible: (projectId: string) => boolean; // ya se ve (es tuyo o ya estabas dentro)
  onJoined: (projectId: string, space: Space) => void;
  onClose: () => void;
}) {
  // undefined = comprobando, null = invitación no válida.
  const [invite, setInvite] = useState<ProjectInvite | null | undefined>(undefined);
  const [name, setName] = useState(defaultName);
  const [where, setWhere] = useState<Space>(space);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    projectInviteInfo(code)
      .then((i) => {
        if (i && accessible(i.projectId)) onJoined(i.projectId, space);
        else setInvite(i);
      })
      .catch(() => setInvite(null));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [code]);

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError("");
    try {
      onJoined(await joinProject(code, name.trim(), where), where);
    } catch {
      setError("No te has podido unir. Puede que el enlace haya caducado.");
      setBusy(false);
    }
  }

  if (invite === undefined) return null;

  if (invite === null) {
    return (
      <Dialog title="Enlace no válido" onClose={onClose}>
        <p className="text-[15px] text-ink-soft">
          El enlace ha caducado o no es correcto. Pide a quien te invitó que te envíe uno nuevo.
        </p>
        <div className="flex justify-end">
          <button type="button" onClick={onClose} className={btnPrimary}>
            Entendido
          </button>
        </div>
      </Dialog>
    );
  }

  return (
    <Dialog title={`Te han invitado a «${invite.projectName}»`} onClose={onClose}>
      <form onSubmit={submit} className="flex flex-col gap-4">
        <p className="text-[15px] text-ink-soft">
          {invite.ownerName ? `${invite.ownerName} quiere compartir este proyecto contigo. ` : ""}
          Veréis las mismas tareas y los cambios de cada uno. Tus otros proyectos siguen siendo privados.
        </p>
        <label className={labelClass}>
          Tu nombre (lo verá el resto del proyecto)
          <input required value={name} onChange={(e) => setName(e.target.value)} className={fieldClass} />
        </label>
        <label className={labelClass}>
          Dónde te sale
          <Select value={where} onChange={(e) => setWhere(e.target.value as Space)}>
            {SPACES.map((s) => (
              <option key={s.id} value={s.id}>
                {s.label}
              </option>
            ))}
          </Select>
        </label>
        {error && (
          <p role="alert" className="text-sm font-semibold text-danger">
            {error}
          </p>
        )}
        <div className="flex justify-end gap-2">
          <button type="button" onClick={onClose} className={btnGhost}>
            Ahora no
          </button>
          <button type="submit" disabled={busy || !name.trim()} className={btnPrimary}>
            Unirme
          </button>
        </div>
      </form>
    </Dialog>
  );
}

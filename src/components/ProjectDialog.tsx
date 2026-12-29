"use client";

import { useState, type ReactNode } from "react";
import { descendantProjectIds, flattenProjects, type Project, type Space } from "@/lib/tasks";
import ColorPicker from "./ColorPicker";
import Dialog, { Select, fieldClass, labelClass } from "./Dialog";
import { ChevronIcon } from "./icons";

// Crear un proyecto (solo hace falta el nombre; color y proyecto padre son opcionales)
// o editar uno existente, que además se puede borrar.
export default function ProjectDialog({
  space,
  projects,
  parentId: initialParent,
  project,
  lockParent,
  share,
  onSave,
  onDelete,
  onClose,
}: {
  space: Space;
  projects: Project[];
  parentId?: string;
  project?: Project; // si viene, se está editando
  lockParent?: boolean; // compartido: no se puede meter dentro de otro proyecto
  // Compartir (proyectos propios de primer nivel): plegado, salvo que se llegue desde las caritas.
  share?: { summary: string; open?: boolean; panel: ReactNode };
  onSave: (p: { name: string; color: string; parentId?: string }) => void;
  onDelete?: () => void;
  onClose: () => void;
}) {
  const [name, setName] = useState(project?.name ?? "");
  const [color, setColor] = useState(project?.color ?? "gray");
  const [shareOpen, setShareOpen] = useState(!!share?.open);
  const [parentId, setParentId] = useState(project ? (project.parentId ?? "") : (initialParent ?? ""));

  // Un proyecto no puede ir dentro de sí mismo ni de uno de sus subproyectos.
  const excluded = new Set(project ? [project.id, ...descendantProjectIds(projects, project.id)] : []);

  function submit(e: React.FormEvent) {
    e.preventDefault();
    if (!name.trim()) return;
    onSave({ name: name.trim(), color, parentId: parentId || undefined });
    onClose();
  }

  // La confirmación la pide quien abre este formulario.
  function remove() {
    onClose();
    onDelete?.();
  }

  return (
    <Dialog title={project ? "Editar proyecto" : "Nuevo proyecto"} onClose={onClose}>
      <form onSubmit={submit} className="flex flex-col gap-4">
        <label className={labelClass}>
          Nombre
          <input value={name} onChange={(e) => setName(e.target.value)} className={fieldClass} />
        </label>

        <ColorPicker value={color} onChange={setColor} />

        {lockParent ? (
          <p className="text-sm text-ink-soft">
            Está compartido, así que no se puede meter dentro de otro proyecto. Para moverlo, antes tienes que dejar de compartirlo.
          </p>
        ) : (
          <label className={labelClass}>
            Dentro de
            <Select value={parentId} onChange={(e) => setParentId(e.target.value)}>
              <option value="">Ninguno (primer nivel)</option>
              {flattenProjects(projects, space)
                .filter(({ project: p }) => !excluded.has(p.id))
                .map(({ project: p, depth }) => (
                  <option key={p.id} value={p.id}>
                    {"   ".repeat(depth) + p.name}
                  </option>
                ))}
            </Select>
          </label>
        )}

        {/* Bloque aparte, con su propio fondo, para no confundir sus botones con los del formulario. */}
        {share && (
          <section className="rounded-xl bg-sunk">
            <button
              type="button"
              onClick={() => setShareOpen((o) => !o)}
              aria-expanded={shareOpen}
              className="flex min-h-11 w-full items-center gap-2 rounded-xl px-3.5 text-left text-sm font-semibold text-ink-soft hover:bg-track"
            >
              <span className="flex-1">Compartir</span>
              <span className="font-medium text-muted">{share.summary}</span>
              <ChevronIcon size={16} open={shareOpen} />
            </button>
            {shareOpen && <div className="border-t border-line px-3.5 pb-3.5 pt-3">{share.panel}</div>}
          </section>
        )}

        <div className={`flex items-center justify-end gap-2 ${share ? "border-t border-line pt-4" : "pt-1"}`}>
          {project && onDelete && (
            <button
              type="button"
              onClick={remove}
              className="mr-auto min-h-11 rounded-lg px-3 text-sm font-semibold text-danger hover:bg-track"
            >
              Borrar proyecto
            </button>
          )}
          <button type="button" onClick={onClose} className="min-h-11 rounded-lg px-4 text-sm font-semibold text-ink-soft hover:bg-track">
            Cancelar
          </button>
          <button
            type="submit"
            disabled={!name.trim()}
            className="min-h-11 rounded-lg bg-accent px-5 text-sm font-bold text-white disabled:opacity-40"
          >
            {project ? "Guardar" : "Crear proyecto"}
          </button>
        </div>
      </form>
    </Dialog>
  );
}

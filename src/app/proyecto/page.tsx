import type { Metadata } from "next";
import OpenProjectInvite from "./OpenProjectInvite";

export const metadata: Metadata = { title: "Proyecto compartido · doneT" };

// Los enlaces para compartir un proyecto (/proyecto/?unirse=CÓDIGO) solo llevan
// hasta la app, que pregunta si unirse.
export default function ProyectoPage() {
  return <OpenProjectInvite />;
}

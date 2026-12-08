import { type Ref, useRef } from "react";
import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";

/** The editor's line height, in pixels (`leading-5`). */
const LINE_HEIGHT = 20;

/**
 * A workflow's YAML in a monospaced text area with line numbers. Lines do
 * not wrap, so each number stays beside its line; the line of an error is
 * marked.
 */
export function WorkflowYamlEditor({
  value,
  onChange,
  readOnly,
  errorLine,
  editorRef,
}: {
  value: string;
  onChange: (value: string) => void;
  readOnly: boolean;
  errorLine: number | null;
  editorRef: Ref<HTMLTextAreaElement>;
}) {
  const { t } = useTranslation();
  const gutter = useRef<HTMLDivElement>(null);
  const lines = value.split("\n").length;

  return (
    <div className="flex overflow-hidden rounded-md border border-input bg-background font-mono text-xs leading-5 ring-offset-background focus-within:ring-2 focus-within:ring-ring focus-within:ring-offset-2">
      <div
        ref={gutter}
        aria-hidden="true"
        className="shrink-0 select-none overflow-hidden border-r bg-muted/40 py-2 text-right tabular-nums text-muted-foreground"
      >
        {Array.from({ length: lines }, (_, index) => (
          <div
            key={index}
            className={cn(
              "px-2",
              index + 1 === errorLine &&
                "bg-destructive/15 font-medium text-destructive",
            )}
          >
            {index + 1}
          </div>
        ))}
        {/* Room for the text area's horizontal scroll bar. */}
        <div className="h-4" />
      </div>
      <textarea
        ref={editorRef}
        value={value}
        readOnly={readOnly}
        aria-label={t("companion.workflows.yaml")}
        spellCheck={false}
        autoCapitalize="off"
        autoCorrect="off"
        autoComplete="off"
        wrap="off"
        rows={Math.min(Math.max(lines + 1, 16), 40)}
        className="min-w-0 flex-1 resize-y whitespace-pre bg-transparent px-3 py-2 outline-none"
        onChange={(event) => onChange(event.target.value)}
        onScroll={(event) => {
          if (gutter.current) {
            gutter.current.scrollTop = event.currentTarget.scrollTop;
          }
        }}
      />
    </div>
  );
}

/** Selects a line of the editor and scrolls it into view. */
export function selectLine(editor: HTMLTextAreaElement | null, line: number) {
  if (!editor) return;
  const lines = editor.value.split("\n");
  const index = Math.min(Math.max(line, 1), lines.length) - 1;
  let start = 0;
  for (let at = 0; at < index; at++) start += lines[at].length + 1;
  editor.focus();
  editor.setSelectionRange(start, start + lines[index].length);
  editor.scrollTop = Math.max(0, (index - 3) * LINE_HEIGHT);
}

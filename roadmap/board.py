# SPDX-License-Identifier: GPL-2.0-or-later
"""Read the developer roadmap directly from the Markdown story tables."""
import argparse
from collections import Counter
from graphlib import TopologicalSorter
from pathlib import Path
import re
from typing import NamedTuple


class Story(NamedTuple):
    wave: str
    state: str
    needs: list[str]
    epic: str
    test: str
    note: str

    def status(self, stories):
        if self.state != "todo":
            return self.state
        return "ready" if all(stories[key].state == "done" for key in self.needs) else "waiting"


def read_board(root):
    stories = {}
    for path in sorted(root.glob("*.md")):
        if path.name == "README.md":
            continue
        lines = path.read_text(encoding="utf-8").splitlines()
        title = re.match(r"# ([A-Z]) ", lines[0] if lines else "")
        if not title:
            raise ValueError(f"{path.name} missing project heading")
        project = title[1]
        epic = None
        for number, line in enumerate(lines, 1):
            if line.startswith("## "):
                heading = re.match(r"## (" + project + r"\d+) ", line)
                epic = heading[1] if heading else None
                continue
            if not line.startswith("|") or line.startswith(("| ID |", "| ---")):
                continue
            location = f"{path.name}:{number}"
            cells = [cell.strip() for cell in line.split("|")[1:-1]]
            if len(cells) != 6 or not all(cells):
                raise ValueError(f"{location} needs six nonempty cells")
            key, wave, state, needs, test, note = cells
            if not epic or not re.fullmatch(project + r"\d{2}", key):
                raise ValueError(f"{location} invalid story or epic ID for {project}")
            if key in stories:
                raise ValueError(f"{location} duplicate {key}")
            if wave not in ("0", "1", "2", "3", "4") or state not in (
                    "todo", "doing", "blocked", "done", "parked"):
                raise ValueError(f"{location} invalid wave or state")
            if state in ("doing", "blocked", "done") and note == "-":
                raise ValueError(f"{location} enter an owner and progress note")
            deps = [] if needs == "-" else needs.split()
            stories[key] = Story(wave, state, deps, epic, test, note)
    if not stories:
        raise ValueError("no roadmap stories found")
    for key, (wave, state, deps, *_) in stories.items():
        for dep in deps:
            if dep not in stories or stories[dep].wave > wave:
                raise ValueError(f"{key} needs unknown or later story {dep}")
            if state in ("doing", "done") and stories[dep].state != "done":
                raise ValueError(f"{key} needs unfinished {dep}")
    TopologicalSorter({key: row.needs for key, row in stories.items()}).prepare()
    return stories


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("view", nargs="?", default="summary",
                        choices=["summary", "ready", "active", "all"])
    parser.add_argument("--wave", choices=list("01234"))
    try:
        stories = read_board(Path(__file__).parent)
    except ValueError as error:
        parser.error(str(error))
    parser.add_argument("--project", choices=sorted({key[0] for key in stories}))
    args = parser.parse_args()
    counts = Counter()
    projects = {}
    epics = set()
    for key in sorted(stories, key=lambda k: (stories[k].wave, k)):
        story = stories[key]
        if (args.wave and args.wave != story.wave) or (args.project and args.project != key[0]):
            continue
        state = story.status(stories)
        counts[state] += 1
        projects.setdefault(key[0], Counter())[state] += 1
        epics.add(story.epic)
        if (args.view == "all" or args.view == "ready" and state == "ready"
                or args.view == "active" and state in ("doing", "blocked")):
            print(f"{key} W{story.wave} {state}  {story.test}")
            waiting = [dep for dep in story.needs if stories[dep].state != "done"]
            if waiting:
                print("    Needs", *waiting)
            if story.note != "-":
                print("   ", story.note)
    if args.view == "summary":
        fields = ("done", "doing", "blocked", "ready", "waiting", "parked")
        print("Project", *(f"{name:>7}" for name in fields))
        for name, row in sorted(projects.items()) + [("Total", counts)]:
            print(f"{name:7}", *(f"{row[field]:7}" for field in fields))
        print(f"{len(projects)} projects, {len(epics)} epics, {counts.total()} stories")


if __name__ == "__main__":
    main()

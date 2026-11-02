<script lang="ts">
  import { S } from "../lib/strings.ts";
</script>

<h1>{S.pageNotes()}</h1>
<p class="empty">{S.notesEmpty()}</p>

<style>
  .empty {
    color: var(--delia-muted);
  }
</style>

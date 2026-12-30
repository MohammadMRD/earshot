// shadcn/ui Dropdown Menu, the parts used here. Not modal: a modal menu, like Select, injects <style> elements, which
// the content security policy forbids.
import type { ComponentProps } from "react";
import { CheckIcon } from "lucide-react";
import { DropdownMenu as Menu } from "radix-ui";
import { cn } from "@/lib/utils";

export const DropdownMenu = (props: ComponentProps<typeof Menu.Root>) => <Menu.Root modal={false} {...props} />;
export const DropdownMenuTrigger = Menu.Trigger, DropdownMenuRadioGroup = Menu.RadioGroup, DropdownMenuGroup = Menu.Group;

export const DropdownMenuContent = ({ className, ...props }: ComponentProps<typeof Menu.Content>) => (
  <Menu.Portal>
    <Menu.Content sideOffset={6} className={cn("z-50 max-h-(--radix-dropdown-menu-content-available-height) min-w-[max(12rem,var(--radix-dropdown-menu-trigger-width))] origin-(--radix-dropdown-menu-content-transform-origin) overflow-y-auto overscroll-contain rounded-xl bg-popover p-1.5 text-popover-foreground shadow-[0_12px_40px_-8px_rgb(0_30_26/0.35)] outline-none data-[side=bottom]:slide-in-from-top-2 data-[side=top]:slide-in-from-bottom-2 data-[state=closed]:animate-out data-[state=closed]:fade-out-0 data-[state=closed]:zoom-out-95 data-[state=open]:animate-in data-[state=open]:fade-in-0 data-[state=open]:zoom-in-95 motion-reduce:animate-none", className)} {...props} />
  </Menu.Portal>
);
export const DropdownMenuLabel = ({ className, ...props }: ComponentProps<typeof Menu.Label>) => (
  <Menu.Label className={cn("px-3 pt-3 pb-1 text-[0.8125rem] text-muted-foreground", className)} {...props} />
);
export const DropdownMenuItem = ({ className, ...props }: ComponentProps<typeof Menu.Item>) => (
  <Menu.Item className={cn("flex min-h-11 cursor-default items-center gap-3 rounded-md px-3 text-[0.9375rem] outline-hidden select-none focus:bg-accent focus:text-accent-foreground data-disabled:opacity-50 [&_svg]:size-4 [&_svg]:text-muted-foreground", className)} {...props} />
);
export const DropdownMenuRadioItem = ({ className, children, ...props }: ComponentProps<typeof Menu.RadioItem>) => (
  <Menu.RadioItem className={cn("relative flex cursor-default min-h-11 items-center rounded-md py-1.5 pr-9 pl-3 text-[0.9375rem] outline-hidden select-none focus:bg-accent focus:text-accent-foreground", className)} {...props}>
    {children}
    <Menu.ItemIndicator className="absolute right-2.5"><CheckIcon className="size-4 text-muted-foreground" /></Menu.ItemIndicator>
  </Menu.RadioItem>
);

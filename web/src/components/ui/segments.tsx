// shadcn/ui Tabs and Radio Group in one shape: a row of choices, one of them set.
import type { ComponentProps } from "react";
import { RadioGroup, Tabs as Primitive } from "radix-ui";
import { cn } from "@/lib/utils";

const row = "flex rounded-full bg-secondary p-1";
const item = "h-9 flex-1 rounded-full px-3 text-[0.9375rem] font-medium whitespace-nowrap text-muted-foreground outline-none relative before:absolute before:inset-x-0 before:-inset-y-1 hover:text-foreground disabled:opacity-50 focus-visible:ring-[3px] focus-visible:ring-ring data-[state=active]:bg-card data-[state=active]:text-foreground data-[state=checked]:bg-card data-[state=checked]:text-foreground";

export const Tabs = Primitive.Root, TabsContent = Primitive.Content;
export const TabsList = ({ className, ...props }: ComponentProps<typeof Primitive.List>) => <Primitive.List className={cn(row, className)} {...props} />;
export const TabsTrigger = (props: ComponentProps<typeof Primitive.Trigger>) => <Primitive.Trigger className={item} {...props} />;

export const Choice = ({ className, ...props }: ComponentProps<typeof RadioGroup.Root>) => <RadioGroup.Root orientation="horizontal" className={cn(row, className)} {...props} />;
export const ChoiceItem = (props: ComponentProps<typeof RadioGroup.Item>) => <RadioGroup.Item className={item} {...props} />;

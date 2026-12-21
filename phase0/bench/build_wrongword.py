"""Builds the wrong-word test set: every word is spelled right, but one is the wrong word for its sentence
("a big complement", "I have went", "married with him"). Hand-written, everyday sentences.

  wrongword_en          rows with split "dev" (tuning) and "test" (held out), one mistake each
  wrongword_correct_en  the same sentences written right, where every flag is a false alarm

Each line below is a sentence with one {wrong|right} choice. Lines go to dev and test in turn, so both have every kind.
Rows: {"id","set","lang","text","start","end","typo","gold","kind","split"}; start/end are code-point offsets.

  python3 phase0/bench/build_wrongword.py
"""
import json, os, re

# words that sound the same or nearly so
SOUND = """
She gave me a nice {complement|compliment} on my new jacket.
The wine is a perfect {compliment|complement} to the cheese.
We had ice cream for {desert|dessert} after dinner.
They drove through the {dessert|desert} for three days without water.
I can't {bare|bear} to watch another episode.
He walked across the hot sand with {bear|bare} feet.
The {plain|plane} landed ten minutes early.
I prefer {plane|plain} yoghurt without sugar.
You have to {weight|wait} three hours for a table.
Please put the {weight|wait} time in the email so people know.
My train is late, so please {weight|wait} for me.
He has lost a lot of {wait|weight} since the summer.
The dog wagged its {tale|tail} when I came home.
She told the children a {tail|tale} about a dragon.
The {male|mail} arrives before noon every day.
Only {mail|male} birds have the bright feathers.
I bought a {pear|pair} of shoes yesterday.
Would you like a {pair|pear} or an apple?
The wind {blue|blew} the papers off the table.
She painted the kitchen {blew|blue} last weekend.
We {eight|ate} dinner at the new place on the corner.
There are {ate|eight} people in the team.
He {new|knew} the answer before anyone else.
We just moved into a {knew|new} apartment.
I {red|read} the whole book in one night.
The {son|sun} was so bright that I needed glasses.
Their {sun|son} just started school.
Could you hold this for an {our|hour} or so?
That is {hour|our} favourite place in the city.
The {flower|flour} is in the cupboard next to the sugar.
He brought her a {flour|flower} from the garden.
I need to {sew|sow} the seeds before the rain comes.
She can {sow|sew} a button on in two minutes.
The {steal|steel} bridge was built in the fifties.
Someone tried to {steel|steal} my bike last night.
We should {meat|meet} for coffee next week.
I stopped eating {meet|meat} two years ago.
The {roll|role} of the manager is to support the team.
She plays the lead {roll|role} in the film.
The {isle|aisle} seat is better on long flights.
I need a new {stationary|stationery} set for writing letters.
The car was {stationery|stationary} when the bus hit it.
He is the {soul|sole} owner of the company.
There was not a {sole|soul} in the street.
The {coarse|course} starts on Monday morning.
The sand on this beach is quite {course|coarse}.
Of {coarse|course} you can bring a friend.
The city {counsel|council} voted against the plan.
She asked a lawyer for {council|counsel} before signing.
Please {higher|hire} someone who knows the system.
The prices are much {hire|higher} than last year.
We drove along the {rode|road} by the sea.
He {road|rode} his bike to work every day.
I {scent|sent} the invoice this morning.
The {sent|scent} of fresh bread filled the kitchen.
The team {one|won} the final by two goals.
Only {won|one} of the keys fits the lock.
She will {brake|break} the record this year.
The {brakes|breaks} between the meetings are too short.
Hit the {breaks|brakes} when you see a red light.
I am {board|bored} because there is nothing to do.
Everyone is on {bored|board} with the new plan.
It is not {fare|fair} that she got twice as much.
The bus {fair|fare} went up again.
He could not {here|hear} what they said on the phone.
The {whether|weather} is lovely this weekend.
I bought a ticket for the show for my {ant|aunt}.
There is an {aunt|ant} on the kitchen table.
The cut on my hand will {heel|heal} in a week.
Her shoe lost its {heal|heel} on the stairs.
The boat has a big white {sale|sail}.
Is the house still for {sail|sale}?
We need to {waist|waste} less food.
The belt goes around your {waste|waist}.
I {guest|guessed} the answer and got it right.
We have a {guessed|guest} staying for the weekend.
Are we {aloud|allowed} to park here?
She read the letter {allowed|aloud} to the class.
He is {two|too} young to drive a car.
They have {too|two} children and a dog.
I will be there in a {minuet|minute}.
The {principle|principal} of the school called my parents.
It is a matter of {principal|principle} for me.
Do you {sea|see} the red car over there?
We swam in the {see|sea} every morning.
Watch out for the {be|bee} on the flower.
The {night|knight} wore heavy armour.
Every {knight|night} I read for half an hour.
Can you {right|write} your name at the top?
You were {write|right} about the date.
I think the company made a big {prophet|profit} this year.
He threw the ball {threw|through} the window.
She {through|threw} the keys across the room.
Turn left at the traffic lights and drive {passed|past} the church.
He {past|passed} the exam on the first try.
"""

# words that look alike or are often mixed up, but do not sound the same
MIXUP = """
I {definitively|definitely} want to come on Saturday.
He was {defiantly|definitely} at home last night.
The new rules do not {effect|affect} us at all.
What {affect|effect} did the medicine have?
I need to {loose|lose} five kilos before summer.
This shirt is too {lose|loose} around the neck.
Everybody came {accept|except} Peter.
I am happy to {except|accept} your offer.
I {except|expect} an answer by Friday.
She can {insure|ensure} that everyone gets the message.
You should {ensure|insure} your bike in case it is stolen.
The new law will {adopt|adapt} to modern needs over time.
They decided to {adapt|adopt} a child from another country.
He tried to {elude|allude} to the problem without naming it.
It was only an optical {allusion|illusion}.
You need to {precede|proceed} to gate twelve.
What is your {personnel|personal} opinion about this?
All {personal|personnel} must wear a badge at work.
I {recon|reckon} we will be done by noon.
Can you {advice|advise} me on which one to buy?
Thanks for the good {advise|advice} last week.
Let's {altar|alter} the plan a little bit.
We have {all ready|already} paid the bill.
The kitchen is {quiet|quite} small for a family.
Please be {quite|quiet} while the baby sleeps.
There is a {costume|custom} of taking your shoes off inside.
She wore a funny {custom|costume} to the party.
We {bough|bought} a new sofa last month.
I {though|thought} you were coming tomorrow.
Even {thought|though} it rained, we had fun.
We went {thorough|through} the list twice.
She did a very {through|thorough} job on the report.
The doctor told me to {breath|breathe} slowly.
Take a deep {breathe|breath} before you start.
I need clean {cloths|clothes} for the trip.
Our {costumers|customers} are very happy with the product.
I would like to {chance|change} my password.
There is a good {change|chance} of rain today.
We are still {wanting|waiting} for the results.
He is a very {experience|experienced} driver.
The {manger|manager} approved the budget.
I have {trail|trial} access for two weeks.
We walked along the forest {trial|trail} for hours.
Please {sing|sign} the contract and send it back.
Can I pay with a credit {car|card}?
I think {were|we're} going to be late.
He {lead|led} the team for six years.
My phone fell on the {flood|floor} and broke.
The {flour|floor} in the hall is wet.
I would {rater|rather} stay at home tonight.
Did you {bright|bring} your laptop?
She works {form|from} home on Fridays.
Please fill in the {from|form} and send it back.
We had a great {tine|time} at the wedding.
I {fell|feel} much better today.
The {sill|still} life painting is worth a fortune.
He is {sill|still} waiting for an answer.
There are many {diary|dairy} products in the fridge.
She writes in her {dairy|diary} every evening.
The meeting was cancelled because the boss was {sic|sick}.
They live in a {quit|quiet} street near the park.
The players trained hard, and their {moral|morale} was high.
The {moral|morale} of the team is very low after the layoffs.
The {morale|moral} of the story is to never give up.
He has a good {since|sense} of humour.
I have lived here {sense|since} 2010.
The soup was so hot that I burned my {tong|tongue}.
We need more {statics|statistics} before we decide.
The {addition|edition} of the book from 1950 is rare.
I would like {edition|addition} time to finish the test.
His handwriting is so bad that it is {eligible|illegible}.
The event will take {please|place} in the main hall.
Could you {place|please} send me the file?
He asked me to {bare|bear} with him for a second.
I look forward to {hear|hearing} from you.
The storm is {eminent|imminent}, so we should leave now.
"""

# the wrong form of a verb, or a verb that does not go with its helper or subject
VERB = """
I have {went|gone} to that restaurant before.
She has {ate|eaten} all the cookies.
He has already {did|done} his homework.
They have {saw|seen} the film twice.
I {seen|saw} him at the station yesterday.
We {done|did} it last week without any help.
She has {wrote|written} three books so far.
He had {drank|drunk} too much coffee.
I should have {took|taken} the earlier train.
He {begun|began} to laugh when he saw the picture.
The phone has {rang|rung} five times today.
Somebody has {stole|stolen} my wallet.
I have never {drove|driven} such a fast car.
You should have {spoke|spoken} to me first.
The glass was already {broke|broken} when I got here.
He has {chose|chosen} the blue one.
We have {knew|known} each other for years.
I have {forgot|forgotten} my password again.
She has {gave|given} me her old phone.
Has he {came|come} home yet?
Did you {went|go} to the party on Friday?
Did she {told|tell} you about the new job?
He didn't {came|come} to work today.
I didn't {knew|know} that you were here.
We didn't {had|have} time to finish it.
She can {sings|sing} really well.
He must {goes|go} to the doctor today.
You should {asks|ask} your boss about that.
I will {called|call} you when I get home.
They could {found|find} the house without a map.
She {don't|doesn't} like spicy food.
He {have|has} two brothers and a sister.
My parents {lives|live} in a small town.
The results {was|were} better than expected.
Everyone {are|is} happy with the new office.
There {is|are} three problems with this plan.
The list of names {are|is} on the table.
My brother {work|works} at the hospital.
This phone {cost|costs} more than my car.
One of my friends {are|is} coming tonight.
I am {go|going} to the gym after work.
They are {wait|waiting} for the bus.
She is {make|making} dinner right now.
I was {walk|walking} home when it started to rain.
He has been {work|working} here since May.
We have {finish|finished} the first part.
The house was {build|built} in 1920.
The email was {send|sent} this morning.
The meeting has been {move|moved} to Tuesday.
I want to {going|go} home now.
He wants to {buys|buy} a new computer.
We need to {found|find} a better solution.
She likes to {reading|read} before bed.
I enjoy {to cook|cooking} for my friends.
He stopped {smoke|smoking} last year.
Thank you for {help|helping} me with the move.
I am used to {get|getting} up early.
Before {leave|leaving}, please turn off the lights.
"""

# wrong small words, and words that mean nearly the same but do not go together
USAGE = """
It depends {of|on} the weather.
She is very good {in|at} maths.
I am interested {for|in} old cars.
We arrived {to|at} the airport at six.
He is married {with|to} my cousin.
I have been here {since|for} three hours.
We have known him {for|since} 2015.
See you {in|on} Monday.
My birthday is {on|in} June.
The meeting starts {on|at} nine o'clock.
I listened {at|to} the radio all morning.
She is afraid {for|of} spiders.
They are waiting {on|for} the bus at the corner.
I agree {to|with} you about that.
He apologised {of|for} being late.
We talked {on|about} the holiday all evening.
I am looking forward {for|to} the weekend.
Congratulations {with|on} your new job!
What do you think {on|of} the new design?
I live {on|in} a small village near the coast.
Thank you {to|for} your help yesterday.
He is responsible {of|for} the whole project.
Can you {borrow|lend} me ten euros until Friday?
May I {lend|borrow} your pen for a second?
She {learned|taught} me how to swim.
He {said|told} me that he was tired.
She {told|said} that she would be late.
We {did|made} a big mistake with the order.
I need to {make|do} my homework before dinner.
How {many|much} money do you have with you?
How {much|many} people are coming to the party?
There are {less|fewer} cars on the road today.
She speaks English very {good|well}.
He is a {well|good} friend of mine.
I am really {exciting|excited} about the trip.
The film was very {bored|boring}, so we left early.
I was {surprising|surprised} by the news.
This book is very {interested|interesting}.
{This|These} shoes are too small for me.
{These|This} phone is brand new.
I like {that|those} pictures on the wall.
My brother and {him|he} are still friends.
Give the keys to {she|her} when you see her.
{Him|He} is the best player on the team.
Can you help {we|us} with the boxes?
I saw {they|them} at the supermarket.
Do you know {there|their} phone number?
She is taller {then|than} her brother.
He runs {fast|faster} than anyone I know.
This is the {better|best} pizza I have ever had.
It is {more|much} better than the old one.
I have {any|no} idea what you mean.
There isn't {some|any} milk left in the fridge.
I don't want {nothing|anything} from the shop.
He works {hardly|hard} every day to feed his family.
I haven't seen her {late|lately}.
They {beat|won} the match last night.
We {won|beat} them by three goals.
Can I {do|ask} you a question?
Please {remember|remind} me to call the bank.
"""

SETS = [("sound", SOUND), ("mixup", MIXUP), ("verb", VERB), ("usage", USAGE)]
CHOICE = re.compile(r"\{([^|}]+)\|([^}]+)\}")


def rows():
    wrong, right = [], []
    for kind, block in SETS:
        for i, line in enumerate(l for l in block.strip().split("\n") if l.strip()):
            split = "dev" if i % 2 == 0 else "test"
            correct = CHOICE.sub(lambda m: m.group(2), line)
            right.append(dict(id=f"wrongword_correct_en_{len(right)}", set="wrongword_correct_en", lang="en",
                              text=correct, split=split))
            # the last choice whose two words differ is the mistake; the others are written right
            choices = [m for m in CHOICE.finditer(line) if m.group(1) != m.group(2)]
            m = choices[-1]
            before = CHOICE.sub(lambda c: c.group(2), line[:m.start()])
            after = CHOICE.sub(lambda c: c.group(2), line[m.end():])
            wrong.append(dict(id=f"wrongword_en_{len(wrong)}", set="wrongword_en", lang="en",
                              text=before + m.group(1) + after, start=len(before), end=len(before) + len(m.group(1)),
                              typo=m.group(1), gold=m.group(2), kind=kind, split=split))
    return wrong, right


def main():
    out = os.path.join(os.path.dirname(__file__), "..", "testsets")
    for name, data in zip(("wrongword_en", "wrongword_correct_en"), rows()):
        with open(os.path.join(out, name + ".jsonl"), "w", encoding="utf-8") as f:
            for r in data:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
        print(name, len(data))


if __name__ == "__main__":
    main()
